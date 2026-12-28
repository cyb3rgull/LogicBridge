// LogicBridge: CoreServices constants Logic imports (values as on macOS) and LSCopyItemInfoForURL.
#include <CoreFoundation/CoreFoundation.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#define EXPORT __attribute__((visibility("default")))
#define K(name, value) EXPORT const CFStringRef name = CFSTR(value);
K(kUTTypeData, "public.data") K(kUTTypeFileURL, "public.file-url") K(kUTTypeFolder, "public.folder")
K(kUTTypeMP3, "public.mp3") K(kUTTypeMPEG4Audio, "public.mpeg-4-audio") K(kUTTypeResolvable, "com.apple.resolvable")
K(kUTTypeWaveformAudio, "com.microsoft.waveform-audio") K(kUTTypeXML, "public.xml")
K(kUTTypeAudioInterchangeFileFormat, "public.aiff-audio") K(kUTTagClassOSType, "com.apple.ostype")
K(kUTTypeTagSpecificationKey, "UTTypeTagSpecification")
#ifndef LB_DARLING_MDQUERY_EXTRAS /* newer Darling MDQuery.c defines these itself (same values) */
K(kMDQueryProgressNotification, "kMDQueryProgressNotification")
K(kMDQueryScopeComputer, "kMDQueryScopeComputer") K(kMDQueryScopeAllIndexed, "kMDQueryScopeAllIndexed")
K(kMDQueryScopeComputerIndexed, "kMDQueryScopeComputerIndexed")
#endif
K(kMDConfigCurrentSearchLevel, "kMDConfigCurrentSearchLevel") K(kMDConfigSearchLevelOff, "kMDConfigSearchLevelOff")
K(kMDConfigSearchLevelReadOnly, "kMDConfigSearchLevelReadOnly") K(kMDConfigSearchLevelReadWrite, "kMDConfigSearchLevelReadWrite")
K(kMDConfigSearchLevelFSSearchOnly, "kMDConfigSearchLevelFSSearchOnly") K(kMDConfigSearchLevelForbidden, "kMDConfigSearchLevelForbidden")
K(kMDConfigSearchLevelTransitioning, "kMDConfigSearchLevelTransitioning")

typedef struct { uint32_t flags; uint32_t filetype; uint32_t creator; CFStringRef extension; } LSItemInfoRecord;
enum { kLSRequestExtension = 1, kLSRequestTypeCreator = 2, kLSRequestBasicFlagsOnly = 4, kLSRequestAppTypeFlags = 8,
       kLSRequestAllFlags = 16, kLSRequestIconAndKind = 32, kLSRequestExtensionFlagsOnly = 64 };
enum { kLSItemInfoIsPlainFile = 1, kLSItemInfoIsPackage = 2, kLSItemInfoIsApplication = 4, kLSItemInfoIsContainer = 8,
       kLSItemInfoIsAliasFile = 16, kLSItemInfoIsSymlink = 32, kLSItemInfoIsInvisible = 64 };

static int lb_is_package_ext(const char* ext)
{
	static const char* pk[] = {"app", "bundle", "framework", "plugin", "component", "vst", "vst3", "logicx", "band",
	                           "kext", "pkg", "mpkg", "rtfd", "sparsebundle", "patch", "pst", "aupreset", NULL};
	for (int i = 0; pk[i]; i++) if (strcasecmp(ext, pk[i]) == 0) return 1;
	return 0;
}

EXPORT int32_t LSCopyItemInfoForURL(CFURLRef url, uint32_t which, LSItemInfoRecord* info)
{
	char path[4096]; struct stat st;
	if (!url || !info) return -50;
	memset(info, 0, sizeof *info);
	if (!CFURLGetFileSystemRepresentation(url, true, (UInt8*)path, sizeof path)) return -50;
	if (lstat(path, &st) != 0) return -43; /* fnfErr */
	const char* slash = strrchr(path, '/'); const char* base = slash ? slash + 1 : path;
	const char* dot = strrchr(base, '.'); const char* ext = (dot && dot != base) ? dot + 1 : NULL;
	if (S_ISLNK(st.st_mode)) { info->flags |= kLSItemInfoIsSymlink; if (stat(path, &st) != 0) return noErr; }
	if (S_ISDIR(st.st_mode)) {
		info->flags |= kLSItemInfoIsContainer;
		if (ext && lb_is_package_ext(ext)) {
			info->flags |= kLSItemInfoIsPackage;
			if (strcasecmp(ext, "app") == 0) info->flags |= kLSItemInfoIsApplication;
		}
	} else info->flags |= kLSItemInfoIsPlainFile;
	if (base[0] == '.') info->flags |= kLSItemInfoIsInvisible;
	if ((which & kLSRequestExtension) && ext)
		info->extension = CFStringCreateWithCString(kCFAllocatorDefault, ext, kCFStringEncodingUTF8);
	return 0;
}
