#pragma once
// LogicBridge: static code-signature validation for Security.framework (SecStaticCodeCheckValidity), done for real.
//
// Logic Pro 13 checks its own bundle against the requirement "anchor apple generic" and offers "Go to App Store" /
// "Quit" when that fails. The guest Security.framework (darling/security/lb_security.c) hands the bundle path, the
// requirement text and the flags to this host export, which validates like macOS does for a static code object:
//   1. the x86_64 slice of the main executable: every code page against the CodeDirectory hashes (all CodeDirectories
//      present, SHA-1 / SHA-256 / SHA-384), and the special slots (Info.plist, requirements, sealed resources,
//      entitlements);
//   2. the CMS signature (Windows CryptoAPI) over the primary CodeDirectory, the alternate CodeDirectories through the
//      signed "cdhashes" attribute (hash agility), and the signer's certificate chain, whose anchor must be the Apple
//      Root CA (that is "anchor apple generic"; the Windows trust store is not consulted for the anchor, as on macOS);
//   3. unless kSecCSDoNotValidateResources: every resource sealed in _CodeSignature/CodeResources ("files2": SHA-256
//      file hashes, symlink targets, nested code by cdhash).
// The result is an Apple OSStatus; nothing is reported valid that was not checked. Known gap: files that the seal does
// not list ("file added" on macOS) are not looked for, because that needs the seal's rules2 regular expressions.
#include <windows.h>
#include <wincrypt.h>
#include <bcrypt.h>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#pragma comment(lib, "crypt32.lib")
#pragma comment(lib, "bcrypt.lib")

extern "C" bool lb_cf_translate_path(const char* path, wchar_t* out, std::size_t capacity);

namespace lb_security {
#define LB_SYSV __attribute__((sysv_abi))

enum : std::int32_t {
	errSecSuccess = 0,
	errSecParam = -50,
	errSecCSUnimplemented = -67072,
	errSecCSStaticCodeNotFound = -67068,
	errSecCSUnsigned = -67062,
	errSecCSSignatureFailed = -67061,
	errSecCSSignatureNotVerifiable = -67060,
	errSecCSSignatureUnsupported = -67059,
	errSecCSResourcesNotSealed = -67057,
	errSecCSResourcesNotFound = -67056,
	errSecCSResourcesInvalid = -67055,
	errSecCSBadResource = -67054,
	errSecCSReqInvalid = -67052,
	errSecCSReqUnsupported = -67051,
	errSecCSReqFailed = -67050,
	errSecCSBadObjectFormat = -67049,
	errSecCSInternalError = -67048,
};
constexpr std::uint32_t kSecCSDoNotValidateExecutable = 1u << 1;
constexpr std::uint32_t kSecCSDoNotValidateResources = 1u << 2;

using Bytes = std::vector<unsigned char>;

inline bool Trace() { static const bool on = std::getenv("LB_TRACE_SECURITY") != nullptr; return on; }
#define LBSEC_NOTE(...) do { if (Trace()) { std::fprintf(stderr, "LB_SECURITY " __VA_ARGS__); std::fputc('\n', stderr); } } while (0)

inline std::wstring Long(const std::filesystem::path& p)
{
	std::wstring w = p.lexically_normal().wstring();
	if (w.rfind(L"\\\\?\\", 0) == 0) return w;
	if (w.size() >= 2 && w[1] == L':') return L"\\\\?\\" + w;
	return w;
}
inline bool ReadAll(const std::filesystem::path& p, Bytes& out)
{
	HANDLE h = CreateFileW(Long(p).c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
		OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
	if (h == INVALID_HANDLE_VALUE) return false;
	LARGE_INTEGER size{};
	if (!GetFileSizeEx(h, &size) || size.QuadPart > (1ll << 32)) { CloseHandle(h); return false; }
	out.resize(static_cast<std::size_t>(size.QuadPart));
	std::size_t done = 0;
	while (done < out.size()) {
		DWORD got = 0, want = static_cast<DWORD>((std::min<std::size_t>)(out.size() - done, 1u << 26));
		if (!::ReadFile(h, out.data() + done, want, &got, nullptr) || got == 0) { CloseHandle(h); return false; }
		done += got;
	}
	CloseHandle(h);
	return true;
}

// ---------------------------------------------------------------- hashing (CNG pseudo handles, Windows 10+)
inline BCRYPT_ALG_HANDLE Alg(int hashType)
{
	switch (hashType) {
	case 1: return BCRYPT_SHA1_ALG_HANDLE;
	case 2: case 3: return BCRYPT_SHA256_ALG_HANDLE;
	case 4: return BCRYPT_SHA384_ALG_HANDLE;
	default: return nullptr;
	}
}
inline std::size_t DigestSize(int hashType) { return hashType == 1 ? 20 : hashType == 2 ? 32 : hashType == 3 ? 20 : hashType == 4 ? 48 : 0; }
inline bool Hash(int hashType, const unsigned char* data, std::size_t size, Bytes& out)
{
	BCRYPT_ALG_HANDLE alg = Alg(hashType);
	if (alg == nullptr) return false;
	BCRYPT_HASH_HANDLE h = nullptr;
	if (BCryptCreateHash(alg, &h, nullptr, 0, nullptr, 0, 0) < 0) return false;
	const std::size_t full = hashType == 1 ? 20 : hashType == 4 ? 48 : 32;
	Bytes digest(full);
	bool ok = true;
	for (std::size_t at = 0; at < size && ok; at += 1u << 30) {
		const ULONG n = static_cast<ULONG>((std::min<std::size_t>)(size - at, 1u << 30));
		ok = BCryptHashData(h, const_cast<PUCHAR>(data + at), n, 0) >= 0;
	}
	ok = ok && BCryptFinishHash(h, digest.data(), static_cast<ULONG>(full), 0) >= 0;
	BCryptDestroyHash(h);
	if (!ok) return false;
	digest.resize(DigestSize(hashType));
	out = std::move(digest);
	return true;
}
inline bool HashFile(int hashType, const std::filesystem::path& p, Bytes& out)
{
	Bytes data;
	if (!ReadAll(p, data)) return false;
	return Hash(hashType, data.data(), data.size(), out);
}

// ---------------------------------------------------------------- Mach-O and the code signature SuperBlob
inline std::uint32_t BE32(const unsigned char* p) { return (std::uint32_t(p[0]) << 24) | (std::uint32_t(p[1]) << 16) | (std::uint32_t(p[2]) << 8) | p[3]; }
inline std::uint64_t BE64(const unsigned char* p) { return (std::uint64_t(BE32(p)) << 32) | BE32(p + 4); }
inline std::uint32_t LE32(const unsigned char* p) { std::uint32_t v; std::memcpy(&v, p, 4); return v; }

struct Signature {
	const unsigned char* slice = nullptr;    // the x86_64 Mach-O
	std::size_t sliceSize = 0;
	const unsigned char* blob = nullptr;     // the SuperBlob
	std::size_t blobSize = 0;
	std::map<std::uint32_t, std::pair<const unsigned char*, std::size_t>> slots;   // slot type -> blob bytes
};

inline bool FindSlice(const Bytes& file, const unsigned char*& slice, std::size_t& size)
{
	if (file.size() < 8) return false;
	const std::uint32_t magic = BE32(file.data());
	if (magic == 0xcafebabe || magic == 0xcafebabf) {
		const bool wide = magic == 0xcafebabf;
		const std::uint32_t n = BE32(file.data() + 4);
		const std::size_t entry = wide ? 32 : 20;
		for (std::uint32_t i = 0; i < n && 8 + (i + 1) * entry <= file.size(); ++i) {
			const unsigned char* a = file.data() + 8 + i * entry;
			if (BE32(a) != 0x01000007) continue;   // CPU_TYPE_X86_64
			const std::uint64_t off = wide ? BE64(a + 8) : BE32(a + 8), sz = wide ? BE64(a + 16) : BE32(a + 12);
			if (off + sz > file.size()) return false;
			slice = file.data() + off; size = static_cast<std::size_t>(sz);
			return true;
		}
		return false;
	}
	if (LE32(file.data()) == 0xfeedfacf && LE32(file.data() + 4) == 0x01000007) { slice = file.data(); size = file.size(); return true; }
	return false;
}

inline std::int32_t ParseSignature(const Bytes& file, Signature& sig)
{
	if (!FindSlice(file, sig.slice, sig.sliceSize)) return errSecCSBadObjectFormat;
	const unsigned char* m = sig.slice;
	if (sig.sliceSize < 32 || LE32(m) != 0xfeedfacf) return errSecCSBadObjectFormat;
	const std::uint32_t ncmds = LE32(m + 16);
	std::size_t at = 32;
	for (std::uint32_t i = 0; i < ncmds && at + 8 <= sig.sliceSize; ++i) {
		const std::uint32_t cmd = LE32(m + at), len = LE32(m + at + 4);
		if (len < 8) break;
		if (cmd == 0x1d) {   // LC_CODE_SIGNATURE
			const std::uint32_t off = LE32(m + at + 8), size = LE32(m + at + 12);
			if (std::size_t(off) + size > sig.sliceSize) return errSecCSBadObjectFormat;
			sig.blob = m + off; sig.blobSize = size;
		}
		at += len;
	}
	if (sig.blob == nullptr) return errSecCSUnsigned;
	if (sig.blobSize < 12 || BE32(sig.blob) != 0xfade0cc0) return errSecCSBadObjectFormat;
	const std::uint32_t total = (std::min<std::uint32_t>)(BE32(sig.blob + 4), static_cast<std::uint32_t>(sig.blobSize)), count = BE32(sig.blob + 8);
	for (std::uint32_t i = 0; i < count && 12 + (i + 1) * 8 <= total; ++i) {
		const std::uint32_t type = BE32(sig.blob + 12 + i * 8), off = BE32(sig.blob + 16 + i * 8);
		if (off + 8 > total) return errSecCSBadObjectFormat;
		const std::uint32_t len = BE32(sig.blob + off + 4);
		if (off + len > total || len < 8) return errSecCSBadObjectFormat;
		sig.slots[type] = {sig.blob + off, len};
	}
	return errSecSuccess;
}

struct CodeDirectory {
	const unsigned char* bytes = nullptr; std::size_t size = 0;
	std::uint32_t version = 0, hashOffset = 0, nSpecial = 0, nCode = 0;
	std::uint64_t codeLimit = 0;
	int hashSize = 0, hashType = 0, pageShift = 0;
	const unsigned char* Slot(int index) const { return bytes + hashOffset + std::int64_t(index) * hashSize; }   // negative = special
};
inline bool ParseCD(const unsigned char* p, std::size_t size, CodeDirectory& cd)
{
	if (size < 44 || BE32(p) != 0xfade0c02) return false;
	cd.bytes = p; cd.size = size;
	cd.version = BE32(p + 8); cd.hashOffset = BE32(p + 16);
	cd.nSpecial = BE32(p + 24); cd.nCode = BE32(p + 28); cd.codeLimit = BE32(p + 32);
	cd.hashSize = p[36]; cd.hashType = p[37]; cd.pageShift = p[39];
	if (cd.version >= 0x20300 && size >= 64) { const std::uint64_t l64 = BE64(p + 56); if (l64) cd.codeLimit = l64; }
	if (DigestSize(cd.hashType) != std::size_t(cd.hashSize) || cd.hashSize == 0) return false;
	if (std::size_t(cd.hashOffset) + std::size_t(cd.nCode) * cd.hashSize > size) return false;
	if (std::size_t(cd.nSpecial) * cd.hashSize > cd.hashOffset) return false;
	return true;
}
inline bool IsZero(const unsigned char* p, int n) { for (int i = 0; i < n; ++i) if (p[i]) return false; return true; }

// ---------------------------------------------------------------- a minimal XML property list reader (CodeResources)
struct PNode {
	enum Kind { None, Dict, Array, Data, String, Bool, Integer } kind = None;
	std::map<std::string, PNode> dict; std::vector<PNode> array; Bytes data; std::string str; bool b = false;
};
struct XmlReader {
	const std::string& s; std::size_t i = 0;
	explicit XmlReader(const std::string& text) : s(text) {}
	bool Tag(std::string& name, bool& closing, bool& empty)
	{
		for (;;) {
			i = s.find('<', i);
			if (i == std::string::npos) return false;
			if (s.compare(i, 4, "<!--") == 0) { i = s.find("-->", i); if (i == std::string::npos) return false; i += 3; continue; }
			if (s.compare(i, 2, "<?") == 0 || s.compare(i, 2, "<!") == 0) { i = s.find('>', i); if (i == std::string::npos) return false; ++i; continue; }
			break;
		}
		const std::size_t end = s.find('>', i);
		if (end == std::string::npos) return false;
		std::string t = s.substr(i + 1, end - i - 1);
		i = end + 1;
		closing = !t.empty() && t[0] == '/';
		empty = !t.empty() && t.back() == '/';
		if (closing) t.erase(0, 1);
		if (empty) t.pop_back();
		const std::size_t sp = t.find_first_of(" \t\r\n");
		name = sp == std::string::npos ? t : t.substr(0, sp);
		return true;
	}
	std::string Text(const std::string& name)
	{
		const std::size_t end = s.find("</" + name + ">", i);
		std::string t = s.substr(i, end == std::string::npos ? std::string::npos : end - i);
		i = end == std::string::npos ? s.size() : end + name.size() + 3;
		std::string out;
		for (std::size_t k = 0; k < t.size(); ++k) {
			if (t[k] == '&') {
				const std::size_t semi = t.find(';', k);
				const std::string ent = t.substr(k + 1, semi - k - 1);
				if (ent == "amp") out += '&'; else if (ent == "lt") out += '<'; else if (ent == "gt") out += '>';
				else if (ent == "quot") out += '"'; else if (ent == "apos") out += '\'';
				else if (!ent.empty() && ent[0] == '#') {
					unsigned long cp = ent.size() > 1 && (ent[1] == 'x' || ent[1] == 'X') ? std::strtoul(ent.c_str() + 2, nullptr, 16) : std::strtoul(ent.c_str() + 1, nullptr, 10);
					if (cp < 0x80) out += char(cp);
					else if (cp < 0x800) { out += char(0xC0 | (cp >> 6)); out += char(0x80 | (cp & 0x3F)); }
					else if (cp < 0x10000) { out += char(0xE0 | (cp >> 12)); out += char(0x80 | ((cp >> 6) & 0x3F)); out += char(0x80 | (cp & 0x3F)); }
					else { out += char(0xF0 | (cp >> 18)); out += char(0x80 | ((cp >> 12) & 0x3F)); out += char(0x80 | ((cp >> 6) & 0x3F)); out += char(0x80 | (cp & 0x3F)); }
				}
				k = semi;
			} else out += t[k];
		}
		return out;
	}
	static Bytes Base64(const std::string& t)
	{
		Bytes out; std::uint32_t acc = 0; int bits = 0;
		for (char c : t) {
			int v;
			if (c >= 'A' && c <= 'Z') v = c - 'A'; else if (c >= 'a' && c <= 'z') v = c - 'a' + 26;
			else if (c >= '0' && c <= '9') v = c - '0' + 52; else if (c == '+') v = 62; else if (c == '/') v = 63; else continue;
			acc = (acc << 6) | v; bits += 6;
			if (bits >= 8) { bits -= 8; out.push_back(static_cast<unsigned char>(acc >> bits)); }
		}
		return out;
	}
	bool Value(const std::string& name, bool empty, PNode& n)
	{
		if (name == "dict") {
			n.kind = PNode::Dict;
			if (empty) return true;
			std::string tag, key; bool closing, e;
			while (Tag(tag, closing, e)) {
				if (closing && tag == "dict") return true;
				if (tag == "key" && !closing) { key = Text("key"); continue; }
				if (!closing) { PNode v; if (!Value(tag, e, v)) return false; n.dict[key] = std::move(v); }
			}
			return false;
		}
		if (name == "array") {
			n.kind = PNode::Array;
			if (empty) return true;
			std::string tag; bool closing, e;
			while (Tag(tag, closing, e)) {
				if (closing && tag == "array") return true;
				if (!closing) { PNode v; if (!Value(tag, e, v)) return false; n.array.push_back(std::move(v)); }
			}
			return false;
		}
		if (name == "data") { n.kind = PNode::Data; if (!empty) n.data = Base64(Text("data")); return true; }
		if (name == "string") { n.kind = PNode::String; if (!empty) n.str = Text("string"); return true; }
		if (name == "integer" || name == "real" || name == "date") { n.kind = PNode::Integer; if (!empty) n.str = Text(name); return true; }
		if (name == "true" || name == "false") { n.kind = PNode::Bool; n.b = name == "true"; return true; }
		return true;
	}
	bool Root(PNode& n)
	{
		std::string tag; bool closing, empty;
		while (Tag(tag, closing, empty)) {
			if (tag == "plist") continue;
			if (!closing) return Value(tag, empty, n);
		}
		return false;
	}
};

// ---------------------------------------------------------------- CMS signature and the Apple anchor
// SHA-256 fingerprint of the Apple Root CA certificate (Apple PKI, https://www.apple.com/certificateauthority/).
static const unsigned char kAppleRootCASha256[32] = {
	0xB0, 0xB1, 0x73, 0x0E, 0xCB, 0xC7, 0xFF, 0x45, 0x05, 0x14, 0x2C, 0x49, 0xF1, 0x29, 0x5E, 0x6E,
	0xDA, 0x6B, 0xCA, 0xED, 0x7E, 0x2C, 0x68, 0xC5, 0xBE, 0x91, 0xB5, 0xA1, 0x10, 0x01, 0xF0, 0x24};

// Verifies the detached CMS signature over `content`, the certificate chain of its signer and the Apple anchor.
// cdhashes receives the hash-agility list ("cdhashes" in the signed attribute 1.2.840.113635.100.9.1).
inline std::int32_t VerifyCMS(const unsigned char* cms, std::size_t cmsSize, const unsigned char* content, std::size_t contentSize,
	std::vector<Bytes>& cdhashes, bool& appleAnchor)
{
	appleAnchor = false;
	if (cmsSize <= 8) return errSecCSUnsigned;   // an empty wrapper: ad-hoc signature
	const BYTE* toBeSigned[] = {content};
	DWORD sizes[] = {static_cast<DWORD>(contentSize)};
	CRYPT_VERIFY_MESSAGE_PARA para{};
	para.cbSize = sizeof para;
	para.dwMsgAndCertEncodingType = X509_ASN_ENCODING | PKCS_7_ASN_ENCODING;
	PCCERT_CONTEXT signer = nullptr;
	if (!CryptVerifyDetachedMessageSignature(&para, 0, cms, static_cast<DWORD>(cmsSize), 1, toBeSigned, sizes, &signer)) {
		LBSEC_NOTE("CMS signature does not verify (0x%08lx)", GetLastError());
		return errSecCSSignatureFailed;
	}
	std::int32_t status = errSecSuccess;
	// The certificates that came with the signature, as extra store for the chain.
	CRYPT_DATA_BLOB cmsBlob{static_cast<DWORD>(cmsSize), const_cast<BYTE*>(cms)};
	HCERTSTORE store = CertOpenStore(CERT_STORE_PROV_PKCS7, X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, 0, 0, &cmsBlob);
	CERT_CHAIN_PARA chainPara{}; chainPara.cbSize = sizeof chainPara;
	PCCERT_CHAIN_CONTEXT chain = nullptr;
	if (!CertGetCertificateChain(nullptr, signer, nullptr, store, &chainPara, CERT_CHAIN_CACHE_END_CERT, nullptr, &chain) || chain->cChain == 0) {
		status = errSecCSSignatureNotVerifiable;
	} else {
		const DWORD tolerated = CERT_TRUST_IS_UNTRUSTED_ROOT | CERT_TRUST_IS_NOT_TIME_VALID | CERT_TRUST_REVOCATION_STATUS_UNKNOWN |
			CERT_TRUST_IS_OFFLINE_REVOCATION | CERT_TRUST_IS_NOT_VALID_FOR_USAGE | CERT_TRUST_HAS_NOT_SUPPORTED_CRITICAL_EXT;
		const PCERT_SIMPLE_CHAIN simple = chain->rgpChain[0];
		const DWORD errors = simple->TrustStatus.dwErrorStatus & ~tolerated;
		LBSEC_NOTE("chain of %lu certificates, Windows status 0x%08lx", simple->cElement, simple->TrustStatus.dwErrorStatus);
		if (errors != 0) status = errSecCSSignatureNotVerifiable;
		else {
			const PCCERT_CONTEXT root = simple->rgpElement[simple->cElement - 1]->pCertContext;
			Bytes fp;
			if (Hash(2, root->pbCertEncoded, root->cbCertEncoded, fp) && std::memcmp(fp.data(), kAppleRootCASha256, 32) == 0) appleAnchor = true;
			LBSEC_NOTE("anchor %s", appleAnchor ? "Apple Root CA" : "is not the Apple Root CA");
		}
		CertFreeCertificateChain(chain);
	}
	// Hash agility: the signed attribute 1.2.840.113635.100.9.1 holds a plist {cdhashes = (<data>...)}.
	HCRYPTMSG msg = CryptMsgOpenToDecode(X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, CMSG_DETACHED_FLAG, 0, 0, nullptr, nullptr);
	if (msg && CryptMsgUpdate(msg, cms, static_cast<DWORD>(cmsSize), TRUE)) {
		DWORD size = 0;
		if (CryptMsgGetParam(msg, CMSG_SIGNER_AUTH_ATTR_PARAM, 0, nullptr, &size) && size) {
			Bytes buf(size);
			if (CryptMsgGetParam(msg, CMSG_SIGNER_AUTH_ATTR_PARAM, 0, buf.data(), &size)) {
				const auto* attrs = reinterpret_cast<CRYPT_ATTRIBUTES*>(buf.data());
				for (DWORD a = 0; a < attrs->cAttr; ++a) {
					if (std::strcmp(attrs->rgAttr[a].pszObjId, "1.2.840.113635.100.9.1") != 0 || attrs->rgAttr[a].cValue == 0) continue;
					// The value is an OCTET STRING with the XML plist.
					const CRYPT_ATTR_BLOB& v = attrs->rgAttr[a].rgValue[0];
					DWORD n = 0;
					if (!CryptDecodeObject(X509_ASN_ENCODING, X509_OCTET_STRING, v.pbData, v.cbData, 0, nullptr, &n)) continue;
					Bytes ob(n);
					if (!CryptDecodeObject(X509_ASN_ENCODING, X509_OCTET_STRING, v.pbData, v.cbData, 0, ob.data(), &n)) continue;
					const auto* os = reinterpret_cast<CRYPT_DATA_BLOB*>(ob.data());
					const std::string xml(reinterpret_cast<const char*>(os->pbData), os->cbData);
					XmlReader r(xml); PNode root;
					if (r.Root(root) && root.kind == PNode::Dict) {
						auto it = root.dict.find("cdhashes");
						if (it != root.dict.end()) for (const auto& d : it->second.array) cdhashes.push_back(d.data);
					}
				}
			}
		}
	}
	if (msg) CryptMsgClose(msg);
	if (store) CertCloseStore(store, 0);
	CertFreeCertificateContext(signer);
	return status;
}

// ---------------------------------------------------------------- bundle layout
struct Bundle {
	std::filesystem::path executable, infoPlist, codeResources, resourceBase;
};
inline bool Locate(const std::filesystem::path& path, Bundle& b)
{
	namespace fs = std::filesystem;
	std::error_code ec;
	if (fs::is_regular_file(Long(path), ec)) { b.executable = path; return true; }
	if (!fs::is_directory(Long(path), ec)) return false;
	fs::path base;
	if (fs::is_directory(Long(path / "Contents"), ec)) base = path / "Contents";                 // .app / .bundle
	else if (fs::is_directory(Long(path / "Versions" / "Current"), ec)) base = path / "Versions" / "Current";   // framework
	else base = path;                                                                             // shallow bundle
	fs::path macos = fs::is_directory(Long(base / "MacOS"), ec) ? base / "MacOS" : base;
	const std::wstring stem = path.stem().wstring();
	if (fs::is_regular_file(Long(macos / stem), ec)) b.executable = macos / stem;
	else {
		for (const auto& e : fs::directory_iterator(Long(macos), ec))
			if (e.is_regular_file(ec)) { if (!b.executable.empty()) { b.executable.clear(); break; } b.executable = e.path(); }
	}
	if (b.executable.empty()) return false;
	b.infoPlist = fs::exists(Long(base / "Info.plist"), ec) ? base / "Info.plist" : base / "Resources" / "Info.plist";
	b.codeResources = base / "_CodeSignature" / "CodeResources";
	b.resourceBase = base;
	return true;
}
inline std::filesystem::path HostPath(const std::filesystem::path& base, const std::string& rel)
{
	// Names with characters Windows refuses are stored as U+F000+c (lb_pathchars.hpp).
	std::wstring w;
	const int n = MultiByteToWideChar(CP_UTF8, 0, rel.c_str(), static_cast<int>(rel.size()), nullptr, 0);
	w.resize(n);
	MultiByteToWideChar(CP_UTF8, 0, rel.c_str(), static_cast<int>(rel.size()), w.data(), n);
	for (auto& c : w) {
		if (c == L'/') c = L'\\';
		else if (c == L':' || c == L'*' || c == L'?' || c == L'"' || c == L'<' || c == L'>' || c == L'|' || c == L'\\')
			c = static_cast<wchar_t>(0xF000 + c);   // a '\\' in a Darwin name is part of the name
	}
	return base / w;
}

inline std::int32_t CodeDirectoryHashOf(const std::filesystem::path& bundleOrFile, std::vector<Bytes>& cdhashes)
{
	Bundle b;
	if (!Locate(bundleOrFile, b)) return errSecCSStaticCodeNotFound;
	Bytes file;
	if (!ReadAll(b.executable, file)) return errSecCSStaticCodeNotFound;
	Signature sig;
	if (const auto s = ParseSignature(file, sig)) return s;
	for (const auto& [type, blob] : sig.slots) {
		if (type != 0 && (type < 0x1000 || type > 0x1004)) continue;
		CodeDirectory cd;
		if (!ParseCD(blob.first, blob.second, cd)) continue;
		Bytes h;
		if (Hash(cd.hashType, cd.bytes, BE32(cd.bytes + 4), h)) cdhashes.push_back(h);
	}
	return errSecSuccess;
}

// ---------------------------------------------------------------- the validation
inline std::int32_t Validate(const std::filesystem::path& path, const std::string& requirement, std::uint32_t flags)
{
	Bundle b;
	if (!Locate(path, b)) return errSecCSStaticCodeNotFound;
	Bytes file;
	if (!ReadAll(b.executable, file)) return errSecCSStaticCodeNotFound;
	Signature sig;
	if (const auto s = ParseSignature(file, sig)) return s;
	// All CodeDirectories (primary at slot 0, alternates 0x1000-0x1004).
	std::vector<CodeDirectory> cds;
	for (const auto& [type, blob] : sig.slots) {
		if (type != 0 && (type < 0x1000 || type > 0x1004)) continue;
		CodeDirectory cd;
		if (!ParseCD(blob.first, blob.second, cd)) return errSecCSSignatureUnsupported;
		cds.push_back(cd);
	}
	if (cds.empty()) return errSecCSUnsigned;
	// 1. code pages and special slots
	Bytes infoPlist, codeResources;
	const bool haveInfo = !b.infoPlist.empty() && ReadAll(b.infoPlist, infoPlist);
	const bool haveRes = !b.codeResources.empty() && ReadAll(b.codeResources, codeResources);
	for (const auto& cd : cds) {
		if (!(flags & kSecCSDoNotValidateExecutable)) {
			if (cd.codeLimit > sig.sliceSize) return errSecCSSignatureFailed;
			const std::uint64_t page = cd.pageShift ? (1ull << cd.pageShift) : cd.codeLimit;
			for (std::uint32_t i = 0; i < cd.nCode; ++i) {
				const std::uint64_t at = std::uint64_t(i) * page;
				if (at >= cd.codeLimit) return errSecCSSignatureFailed;
				Bytes h;
				if (!Hash(cd.hashType, sig.slice + at, static_cast<std::size_t>((std::min)(page, cd.codeLimit - at)), h)) return errSecCSInternalError;
				if (std::memcmp(h.data(), cd.Slot(int(i)), cd.hashSize) != 0) { LBSEC_NOTE("code page %u differs (hash type %d)", i, cd.hashType); return errSecCSSignatureFailed; }
			}
		}
		auto special = [&](int slot, const unsigned char* data, std::size_t size, bool present) -> std::int32_t {
			if (std::uint32_t(slot) > cd.nSpecial) return errSecSuccess;
			const unsigned char* want = cd.Slot(-slot);
			if (IsZero(want, cd.hashSize)) return errSecSuccess;
			if (!present) return slot == 3 ? errSecCSResourcesNotFound : errSecCSSignatureFailed;
			Bytes h;
			if (!Hash(cd.hashType, data, size, h)) return errSecCSInternalError;
			if (std::memcmp(h.data(), want, cd.hashSize) != 0) { LBSEC_NOTE("special slot %d differs", slot); return slot == 3 ? errSecCSResourcesInvalid : errSecCSSignatureFailed; }
			return errSecSuccess;
		};
		auto blobOf = [&](std::uint32_t type) { auto it = sig.slots.find(type); return it == sig.slots.end() ? std::pair<const unsigned char*, std::size_t>{nullptr, 0} : it->second; };
		if (const auto s = special(1, infoPlist.data(), infoPlist.size(), haveInfo)) return s;
		{ auto r = blobOf(2); if (const auto s = special(2, r.first, r.second, r.first != nullptr)) return s; }
		if (const auto s = special(3, codeResources.data(), codeResources.size(), haveRes)) return s;
		{ auto e = blobOf(5); if (const auto s = special(5, e.first, e.second, e.first != nullptr)) return s; }
		{ auto e = blobOf(7); if (const auto s = special(7, e.first, e.second, e.first != nullptr)) return s; }
	}
	// 2. CMS over the primary CodeDirectory, alternates bound through the signed cdhashes
	auto cms = sig.slots.find(0x10000);
	if (cms == sig.slots.end()) return errSecCSUnsigned;
	const CodeDirectory& primary = cds.front();
	std::vector<Bytes> signedHashes;
	bool appleAnchor = false;
	if (const auto s = VerifyCMS(cms->second.first + 8, cms->second.second - 8, primary.bytes, BE32(primary.bytes + 4), signedHashes, appleAnchor)) return s;
	for (std::size_t k = 1; k < cds.size(); ++k) {
		Bytes h;
		Hash(cds[k].hashType, cds[k].bytes, BE32(cds[k].bytes + 4), h);
		bool bound = false;
		for (const auto& sh : signedHashes) if (sh.size() <= h.size() && std::memcmp(sh.data(), h.data(), sh.size()) == 0) bound = true;
		if (!bound) { LBSEC_NOTE("alternate CodeDirectory %zu is not covered by the signature", k); return errSecCSSignatureFailed; }
	}
	// 3. sealed resources
	if (!(flags & kSecCSDoNotValidateResources) && haveRes) {
		const std::string xml(codeResources.begin(), codeResources.end());
		XmlReader r(xml); PNode root;
		if (!r.Root(root) || root.kind != PNode::Dict) return errSecCSResourcesInvalid;
		auto files = root.dict.find("files2");
		if (files == root.dict.end()) return errSecCSResourcesNotSealed;
		std::size_t checked = 0;
		for (const auto& [rel, entry] : files->second.dict) {
			const auto host = HostPath(b.resourceBase, rel);
			const PNode* e = &entry;
			bool optional = false;
			if (e->kind == PNode::Dict) { auto o = e->dict.find("optional"); optional = o != e->dict.end() && o->second.b; }
			std::error_code ec;
			if (e->kind == PNode::Dict && e->dict.count("symlink")) {
				const std::wstring target = std::filesystem::read_symlink(Long(host), ec).wstring();
				std::wstring want = HostPath(std::filesystem::path(), e->dict.at("symlink").str).wstring();
				if (ec || target != want) { if (optional && ec) continue; LBSEC_NOTE("symlink differs: %s", rel.c_str()); return errSecCSBadResource; }
				++checked; continue;
			}
			if (e->kind == PNode::Dict && e->dict.count("cdhash")) {
				std::vector<Bytes> nested;
				if (CodeDirectoryHashOf(host, nested) != errSecSuccess) { if (optional) continue; LBSEC_NOTE("nested code missing: %s", rel.c_str()); return errSecCSResourcesNotFound; }
				const Bytes& want = e->dict.at("cdhash").data;
				bool match = false;
				for (const auto& h : nested) if (want.size() <= h.size() && std::memcmp(want.data(), h.data(), want.size()) == 0) match = true;
				if (!match) { LBSEC_NOTE("nested code differs: %s", rel.c_str()); return errSecCSBadResource; }
				++checked; continue;
			}
			const Bytes* want = nullptr; int type = 2;
			if (e->kind == PNode::Data) { want = &e->data; type = 1; }
			else if (e->kind == PNode::Dict) {
				if (auto h2 = e->dict.find("hash2"); h2 != e->dict.end()) want = &h2->second.data;
				else if (auto h1 = e->dict.find("hash"); h1 != e->dict.end()) { want = &h1->second.data; type = 1; }
			}
			if (want == nullptr) continue;
			if (!std::filesystem::is_regular_file(Long(host), ec)) { if (optional) continue; LBSEC_NOTE("resource missing: %s", rel.c_str()); return errSecCSResourcesNotFound; }
			Bytes h;
			if (!HashFile(type, host, h)) return errSecCSResourcesInvalid;
			if (h.size() < want->size() || std::memcmp(h.data(), want->data(), want->size()) != 0) { LBSEC_NOTE("resource differs: %s", rel.c_str()); return errSecCSBadResource; }
			++checked;
		}
		LBSEC_NOTE("%zu sealed resources verified", checked);
	}
	// 4. the requirement
	std::string req = requirement;
	while (!req.empty() && (req.back() == ' ' || req.back() == '\n')) req.pop_back();
	while (!req.empty() && req.front() == ' ') req.erase(0, 1);
	if (req.empty()) return errSecSuccess;
	if (req == "anchor apple generic") return appleAnchor ? errSecSuccess : errSecCSReqFailed;
	LBSEC_NOTE("requirement not supported: %s", req.c_str());
	return errSecCSReqUnsupported;
}


// ---------------------------------------------------------------- CMSDecoder (attached SignedData, e.g. the receipt)
// Decodes a CMS SignedData message with its content inside (Logic's Mac App Store receipt), verifies the signature of
// signer 0 and its certificate chain. The chain counts as trusted when it ends at the Apple Root CA or at a root that
// Windows trusts (Basic X.509 policy; the Apple Root CA is a system anchor on macOS). Returns the number of signers, or
// -1 when the bytes are not a CMS message. content receives up to capacity bytes; *contentLen the full length.
// *signerStatus: 1 kCMSSignerValid, 3 kCMSSignerInvalidSignature, 4 kCMSSignerInvalidCert (Apple's CMSSignerStatus).
LB_SYSV inline std::int32_t CmsDecode(const void* message, std::uint64_t length, void* content, std::uint64_t capacity,
	std::uint64_t* contentLen, std::int32_t* signerStatus, std::int32_t* certResult)
{
	if (message == nullptr || length == 0 || contentLen == nullptr || signerStatus == nullptr || certResult == nullptr) return -1;
	*contentLen = 0; *signerStatus = 0; *certResult = 0;
	HCRYPTMSG msg = CryptMsgOpenToDecode(X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, 0, 0, 0, nullptr, nullptr);
	if (msg == nullptr) return -1;
	if (!CryptMsgUpdate(msg, static_cast<const BYTE*>(message), static_cast<DWORD>(length), TRUE)) { CryptMsgClose(msg); return -1; }
	DWORD size = 0, signers = 0, cb = sizeof signers;
	CryptMsgGetParam(msg, CMSG_SIGNER_COUNT_PARAM, 0, &signers, &cb);
	if (CryptMsgGetParam(msg, CMSG_CONTENT_PARAM, 0, nullptr, &size)) {
		Bytes data(size);
		if (CryptMsgGetParam(msg, CMSG_CONTENT_PARAM, 0, data.data(), &size)) {
			*contentLen = size;
			if (content && capacity) std::memcpy(content, data.data(), static_cast<std::size_t>((std::min<std::uint64_t>)(capacity, size)));
		}
	}
	if (signers > 0) {
		CRYPT_DATA_BLOB blob{static_cast<DWORD>(length), static_cast<BYTE*>(const_cast<void*>(message))};
		HCERTSTORE store = CertOpenStore(CERT_STORE_PROV_PKCS7, X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, 0, 0, &blob);
		DWORD infoSize = 0;
		PCCERT_CONTEXT signer = nullptr;
		if (store && CryptMsgGetParam(msg, CMSG_SIGNER_CERT_INFO_PARAM, 0, nullptr, &infoSize)) {
			Bytes info(infoSize);
			if (CryptMsgGetParam(msg, CMSG_SIGNER_CERT_INFO_PARAM, 0, info.data(), &infoSize))
				signer = CertGetSubjectCertificateFromStore(store, X509_ASN_ENCODING | PKCS_7_ASN_ENCODING, reinterpret_cast<PCERT_INFO>(info.data()));
		}
		if (signer == nullptr) *signerStatus = 4;
		else if (!CryptMsgControl(msg, 0, CMSG_CTRL_VERIFY_SIGNATURE, signer->pCertInfo)) {
			*signerStatus = 3; LBSEC_NOTE("receipt signature does not verify (0x%08lx)", GetLastError());
		} else {
			CERT_CHAIN_PARA chainPara{}; chainPara.cbSize = sizeof chainPara;
			PCCERT_CHAIN_CONTEXT chain = nullptr;
			bool trusted = false;
			if (CertGetCertificateChain(nullptr, signer, nullptr, store, &chainPara, 0, nullptr, &chain) && chain->cChain) {
				const PCERT_SIMPLE_CHAIN simple = chain->rgpChain[0];
				const DWORD tolerated = CERT_TRUST_REVOCATION_STATUS_UNKNOWN | CERT_TRUST_IS_OFFLINE_REVOCATION | CERT_TRUST_IS_UNTRUSTED_ROOT;
				const PCCERT_CONTEXT root = simple->rgpElement[simple->cElement - 1]->pCertContext;
				Bytes fp;
				const bool apple = Hash(2, root->pbCertEncoded, root->cbCertEncoded, fp) && std::memcmp(fp.data(), kAppleRootCASha256, 32) == 0;
				const DWORD status = simple->TrustStatus.dwErrorStatus;
				trusted = (status & ~tolerated) == 0 && (apple || (status & CERT_TRUST_IS_UNTRUSTED_ROOT) == 0);
				LBSEC_NOTE("receipt chain of %lu, Windows status 0x%08lx, anchor %s", simple->cElement, status, apple ? "Apple Root CA" : "other");
				CertFreeCertificateChain(chain);
			}
			*signerStatus = trusted ? 1 : 4;
			*certResult = trusted ? 0 : -67843;   // errSecNotTrusted
		}
		if (signer) CertFreeCertificateContext(signer);
		if (store) CertCloseStore(store, 0);
	}
	CryptMsgClose(msg);
	std::fprintf(stderr, "LB_SECURITY CMSDecoder: %lu signer(s), %llu content bytes, signer status %d\n", signers,
		static_cast<unsigned long long>(*contentLen), *signerStatus);
	return static_cast<std::int32_t>(signers);
}

// Host export for the guest Security.framework. path: a guest (Darwin) path.
LB_SYSV inline std::int32_t CheckStaticCode(const char* path, const char* requirement, std::uint32_t flags)
{
	if (path == nullptr) return errSecParam;
	wchar_t native[32768];
	if (!lb_cf_translate_path(path, native, 32760)) return errSecCSStaticCodeNotFound;
	const std::string key = std::string(path) + '\n' + (requirement ? requirement : "") + '\n' + std::to_string(flags);
	static std::mutex lock;
	static std::map<std::string, std::int32_t> results;   // a bundle is checked once per process
	{ std::lock_guard g(lock); auto it = results.find(key); if (it != results.end()) return it->second; }
	const ULONGLONG t0 = GetTickCount64();
	std::int32_t status;
	try { status = Validate(std::filesystem::path(native), requirement ? requirement : "", flags); }
	catch (...) { status = errSecCSInternalError; }
	std::fprintf(stderr, "LB_SECURITY SecStaticCodeCheckValidity %s requirement=\"%s\" flags=0x%x -> %d (%llu ms)\n", path,
		requirement ? requirement : "", flags, status, static_cast<unsigned long long>(GetTickCount64() - t0));
	std::lock_guard g(lock);
	results[key] = status;
	return status;
}
LB_SYSV inline std::int32_t StaticCodeExists(const char* path)
{
	wchar_t native[32768];
	if (path == nullptr || !lb_cf_translate_path(path, native, 32760)) return errSecCSStaticCodeNotFound;
	Bundle b;
	return Locate(std::filesystem::path(native), b) ? errSecSuccess : errSecCSStaticCodeNotFound;
}

inline std::uintptr_t Resolve(const char* name)
{
	if (name == nullptr) return 0;
	const char* n = name;
	while (*n == '_') ++n;
	if (std::strncmp(n, "lbsec_", 6) != 0) return 0;
	if (std::strcmp(n, "lbsec_check_static_code") == 0) return reinterpret_cast<std::uintptr_t>(&CheckStaticCode);
	if (std::strcmp(n, "lbsec_static_code_exists") == 0) return reinterpret_cast<std::uintptr_t>(&StaticCodeExists);
	if (std::strcmp(n, "lbsec_cms_decode") == 0) return reinterpret_cast<std::uintptr_t>(&CmsDecode);
	return 0;
}
#undef LB_SYSV
#undef LBSEC_NOTE
} // namespace lb_security
