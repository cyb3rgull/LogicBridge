/*
 LogicBridge: /usr/lib/libAppleArchive.dylib for the guest.

 Apple Archive as Logic Pro uses it (MASearchKit: incremental content database updates and content packages
 from audiocontentdownload.apple.com, *.aar):

 - Byte streams: files (AAFileStreamOpenWithPath / WithFD) and decompression (AADecompressionInputStreamOpen).
   Compressed streams are block streams "pbz?" (magic, block size, then per block raw size, compressed size and
   data, big-endian): pbze LZFSE (Apple's open-source lzfse, also lzvn), pbzz zlib, pbz4 LZ4 ("bv41" frames),
   pbz- stored. pbzx (LZMA) and pbzb (LZBITMAP) are reported as unsupported. A stream without such a magic is
   passed through unchanged.
 - Archive streams: decoding AA01/YAA1 entries (AADecodeArchiveInputStreamOpen, AAArchiveStreamReadHeader) and
   extracting them into a directory (AAExtractArchiveOutputStreamOpen, AAArchiveStreamProcess): directories,
   regular files (DAT blob), symbolic links (LNK), permissions (MOD) and modification times (MTM).
   Entry paths must be relative and stay inside the target directory.
 - Headers: key lookup, strings, unsigned integers, blob sizes and offsets.
 - AAArchiveStreamReadBlob: forward-only, including partial reads and skipped fields.

 Field encoding (the format of the files): "AA01", uint16 header size, then fields of a 3-letter key and a type
 letter: '*' flag, '1' '2' '4' '8' unsigned little-endian, 'P' string (uint16 length), 'S' seconds (8 bytes),
 'T' seconds and nanoseconds (12 bytes), 'A' 'B' 'C' blobs (uint16/32/64 size; the blob data follows the header
 in field order), 'F' digests (size by key: CKS 4, SH1 20, SH2 32, SH3 48, SH5 64).

 Writing archives (AAEncodeArchiveOutputStreamOpen, AACompressionOutputStreamOpen, AAPathListCreateWithDirectoryContents,
 AAArchiveStreamWritePathList; used for exports) is not implemented yet: those openers answer NULL and the
 calls -1, as Apple's library does for input it cannot use.
*/
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <zlib.h>
#include "lzfse.h"

#define EXPORT __attribute__((visibility("default")))

static int traced(void) {
    static int value = -1;
    if (value < 0) value = getenv("LB_TRACE_APPLEARCHIVE") != NULL;
    return value;
}
#define TRACE(...) do { if (traced()) fprintf(stderr, "LB_APPLEARCHIVE " __VA_ARGS__); } while (0)

static void note(const char *function) { TRACE("%s: not implemented, fails\n", function); }
#define FAIL_NULL(name, ...) EXPORT void *name(__VA_ARGS__) { note(#name); return NULL; }
#define FAIL_INT(name, ...) EXPORT int name(__VA_ARGS__) { note(#name); return -1; }

/* ---------------------------------------------------------------- byte streams */

typedef struct ByteStream ByteStream;
struct ByteStream {
    ssize_t (*read)(ByteStream *s, void *buffer, size_t size);
    int (*close)(ByteStream *s);
};

static ssize_t readFully(ByteStream *s, void *buffer, size_t size) {
    size_t done = 0;
    while (done < size) {
        ssize_t n = s->read(s, (char *)buffer + done, size - done);
        if (n < 0) return -1;
        if (n == 0) break;
        done += (size_t)n;
    }
    return (ssize_t)done;
}

typedef struct { ByteStream base; int fd; int automaticClose; } FileStream;

static ssize_t fileRead(ByteStream *s, void *buffer, size_t size) {
    for (;;) {
        ssize_t n = read(((FileStream *)s)->fd, buffer, size);
        if (n < 0 && errno == EINTR) continue;
        return n;
    }
}
static int fileClose(ByteStream *s) {
    FileStream *f = (FileStream *)s;
    int result = f->automaticClose && f->fd >= 0 ? close(f->fd) : 0;
    free(f);
    return result;
}

EXPORT void *AAFileStreamOpenWithFD(int fd, int automatic_close) {
    if (fd < 0) return NULL;
    FileStream *f = calloc(1, sizeof *f);
    if (!f) return NULL;
    f->base.read = fileRead; f->base.close = fileClose; f->fd = fd; f->automaticClose = automatic_close;
    return f;
}

EXPORT void *AAFileStreamOpenWithPath(const char *path, int flags, int mode) {
    if (!path) return NULL;
    if ((flags & O_ACCMODE) != O_RDONLY) { TRACE("AAFileStreamOpenWithPath %s: writing not implemented\n", path); return NULL; }
    int fd = open(path, flags, mode);
    if (fd < 0) { TRACE("AAFileStreamOpenWithPath %s: %s\n", path, strerror(errno)); return NULL; }
    TRACE("AAFileStreamOpenWithPath %s\n", path);
    return AAFileStreamOpenWithFD(fd, 1);
}

/* Decompression: "pbz?" block streams. */
typedef struct {
    ByteStream base;
    ByteStream *source;
    char algorithm;          /* 'e' lzfse, 'z' zlib, '4' lz4, '-' stored, 0 = pass through */
    unsigned char head[12];  /* bytes read while detecting the format */
    size_t headLength, headOffset;
    unsigned char *block; size_t blockLength, blockOffset;
    int failed, ended;
} DecompressStream;

static uint64_t be64(const unsigned char *p) { uint64_t v = 0; for (int i = 0; i < 8; i++) v = v << 8 | p[i]; return v; }
static uint32_t le32(const unsigned char *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }

/* Apple's LZ4 framing ("bv41" raw-size compressed-size data, "bv4-" size data, "bv4$" end) around LZ4 blocks. */
static ssize_t lz4Block(unsigned char *out, size_t outSize, const unsigned char *in, size_t inSize) {
    size_t ip = 0, op = 0;
    while (ip < inSize) {
        unsigned token = in[ip++];
        size_t literal = token >> 4;
        if (literal == 15) { unsigned b; do { if (ip >= inSize) return -1; b = in[ip++]; literal += b; } while (b == 255); }
        if (ip + literal > inSize || op + literal > outSize) return -1;
        memcpy(out + op, in + ip, literal); ip += literal; op += literal;
        if (ip >= inSize) break;
        if (ip + 2 > inSize) return -1;
        size_t offset = in[ip] | (size_t)in[ip + 1] << 8; ip += 2;
        size_t match = (token & 15) + 4;
        if ((token & 15) == 15) { unsigned b; do { if (ip >= inSize) return -1; b = in[ip++]; match += b; } while (b == 255); }
        if (offset == 0 || offset > op || op + match > outSize) return -1;
        for (size_t i = 0; i < match; i++, op++) out[op] = out[op - offset];
    }
    return (ssize_t)op;
}
static ssize_t lz4Apple(unsigned char *out, size_t outSize, const unsigned char *in, size_t inSize) {
    size_t ip = 0, op = 0;
    while (ip + 4 <= inSize) {
        if (!memcmp(in + ip, "bv4$", 4)) return (ssize_t)op;
        if (!memcmp(in + ip, "bv41", 4)) {
            if (ip + 12 > inSize) return -1;
            uint32_t raw = le32(in + ip + 4), size = le32(in + ip + 8);
            ip += 12;
            if (ip + size > inSize || op + raw > outSize) return -1;
            if (lz4Block(out + op, raw, in + ip, size) != (ssize_t)raw) return -1;
            ip += size; op += raw;
        } else if (!memcmp(in + ip, "bv4-", 4)) {
            if (ip + 8 > inSize) return -1;
            uint32_t raw = le32(in + ip + 4);
            ip += 8;
            if (ip + raw > inSize || op + raw > outSize) return -1;
            memcpy(out + op, in + ip, raw); ip += raw; op += raw;
        } else return -1;
    }
    return (ssize_t)op;
}

static int decompressNextBlock(DecompressStream *d) {
    unsigned char sizes[16];
    ssize_t n = readFully(d->source, sizes, 16);
    if (n == 0) { d->ended = 1; return 0; }
    if (n != 16) return -1;
    uint64_t raw = be64(sizes), size = be64(sizes + 8);
    if (raw > (1ull << 31) || size > (1ull << 31)) return -1;
    unsigned char *in = malloc(size ? size : 1), *out = malloc(raw + 64);
    if (!in || !out || readFully(d->source, in, size) != (ssize_t)size) { free(in); free(out); return -1; }
    ssize_t produced = -1;
    if (size == raw || d->algorithm == '-') { memcpy(out, in, size); produced = (ssize_t)size; }
    else if (d->algorithm == 'e') produced = (ssize_t)lzfse_decode_buffer(out, raw + 64, in, size, NULL);
    else if (d->algorithm == '4') produced = lz4Apple(out, raw, in, size);
    else if (d->algorithm == 'z') {
        z_stream z; memset(&z, 0, sizeof z);
        /* Apple's zlib streams are raw deflate; a zlib header is accepted too. */
        int bits = size >= 2 && (in[0] & 0x0f) == 8 && ((in[0] << 8) | in[1]) % 31 == 0 ? 15 : -15;
        if (inflateInit2(&z, bits) == Z_OK) {
            z.next_in = in; z.avail_in = (uInt)size; z.next_out = out; z.avail_out = (uInt)raw;
            int status = inflate(&z, Z_FINISH);
            if (status == Z_STREAM_END || status == Z_OK || status == Z_BUF_ERROR) produced = (ssize_t)(raw - z.avail_out);
            inflateEnd(&z);
        }
    }
    free(in);
    if (produced != (ssize_t)raw) { TRACE("block decompression failed (%c): %zd of %llu bytes\n", d->algorithm, produced, (unsigned long long)raw); free(out); return -1; }
    free(d->block);
    d->block = out; d->blockLength = raw; d->blockOffset = 0;
    return 1;
}

static ssize_t decompressRead(ByteStream *s, void *buffer, size_t size) {
    DecompressStream *d = (DecompressStream *)s;
    if (d->failed) return -1;
    size_t done = 0;
    while (done < size && d->headOffset < d->headLength)
        ((unsigned char *)buffer)[done++] = d->head[d->headOffset++];
    if (!d->algorithm) {
        if (done == size) return (ssize_t)done;
        ssize_t n = d->source->read(d->source, (char *)buffer + done, size - done);
        return n < 0 ? (done ? (ssize_t)done : -1) : (ssize_t)(done + (size_t)n);
    }
    while (done < size) {
        if (d->blockOffset == d->blockLength) {
            if (d->ended) break;
            int status = decompressNextBlock(d);
            if (status < 0) { d->failed = 1; return done ? (ssize_t)done : -1; }
            if (status == 0) break;
            continue;
        }
        size_t take = d->blockLength - d->blockOffset;
        if (take > size - done) take = size - done;
        memcpy((char *)buffer + done, d->block + d->blockOffset, take);
        d->blockOffset += take; done += take;
    }
    return (ssize_t)done;
}

static int decompressClose(ByteStream *s) {
    DecompressStream *d = (DecompressStream *)s;
    free(d->block);
    free(d);
    return 0;
}

EXPORT void *AADecompressionInputStreamOpen(void *compressed, uint64_t flags, int n_threads) {
    (void)flags; (void)n_threads;
    if (!compressed) return NULL;
    DecompressStream *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    d->base.read = decompressRead; d->base.close = decompressClose; d->source = compressed;
    ssize_t n = readFully(d->source, d->head, 12);
    if (n < 0) { free(d); return NULL; }
    if (n == 12 && !memcmp(d->head, "pbz", 3)) {
        char algorithm = (char)d->head[3];
        if (algorithm != 'e' && algorithm != 'z' && algorithm != '4' && algorithm != '-') {
            TRACE("AADecompressionInputStreamOpen: compression pbz%c not supported\n", algorithm);
            free(d);
            return NULL;
        }
        d->algorithm = algorithm;
        d->headLength = d->headOffset = 0;
    } else {
        d->headLength = (size_t)n;
    }
    TRACE("AADecompressionInputStreamOpen: %s\n", d->algorithm ? "pbz block stream" : "not compressed");
    return d;
}

EXPORT int AAByteStreamClose(void *s) {
    if (!s) return 0;
    return ((ByteStream *)s)->close(s);
}

/* ---------------------------------------------------------------- headers */

typedef struct {
    uint32_t key;        /* three ASCII letters, little-endian: 'P' | 'A' << 8 | 'T' << 16 */
    char type;
    uint64_t value;      /* integers, seconds, blob size */
    uint32_t nanoseconds;
    char *string;        /* 'P' */
    size_t stringLength;
} Field;

typedef struct {
    Field *fields;
    uint32_t count;
} Header;

static void headerFree(Header *h) {
    if (!h) return;
    for (uint32_t i = 0; i < h->count; i++) free(h->fields[i].string);
    free(h->fields);
    free(h);
}

EXPORT void AAHeaderDestroy(void *header) { headerFree(header); }

EXPORT int AAHeaderGetKeyIndex(void *header, uint32_t key) {
    Header *h = header;
    if (!h) return -1;
    key &= 0xffffff;
    for (uint32_t i = 0; i < h->count; i++) if (h->fields[i].key == key) return (int)i;
    return -1;
}

EXPORT int AAHeaderGetFieldString(void *header, uint32_t i, size_t capacity, char *value, size_t *length) {
    Header *h = header;
    if (!h || i >= h->count || h->fields[i].type != 'P') return -1;
    Field *f = &h->fields[i];
    if (length) *length = f->stringLength;
    if (value) {
        if (capacity < f->stringLength + 1) return -1;
        memcpy(value, f->string, f->stringLength);
        value[f->stringLength] = 0;
    }
    return 0;
}

EXPORT int AAHeaderGetFieldUInt(void *header, uint32_t i, uint64_t *value) {
    const Header *h = header;
    if (!h || i >= h->count || !value) return -1;
    const Field *f = &h->fields[i];
    if (f->type != '1' && f->type != '2' && f->type != '4' && f->type != '8') return -1;
    *value = f->value;
    return 0;
}

static int keyIs(const Field *f, const char *name) {
    return f->key == ((uint32_t)(unsigned char)name[0] | (uint32_t)(unsigned char)name[1] << 8 | (uint32_t)(unsigned char)name[2] << 16);
}

static const Field *findField(const Header *h, const char *name) {
    for (uint32_t i = 0; i < h->count; i++) if (keyIs(&h->fields[i], name)) return &h->fields[i];
    return NULL;
}

/* Parses the fields of one header (after magic and size). */
static Header *parseHeader(const unsigned char *p, size_t size) {
    Header *h = calloc(1, sizeof *h);
    if (!h) return NULL;
    size_t at = 0, capacity = 0;
    while (at + 4 <= size) {
        if (h->count == capacity) {
            capacity = capacity ? capacity * 2 : 16;
            Field *grown = realloc(h->fields, capacity * sizeof(Field));
            if (!grown) goto fail;
            h->fields = grown;
        }
        Field *f = &h->fields[h->count];
        memset(f, 0, sizeof *f);
        f->key = (uint32_t)p[at] | (uint32_t)p[at + 1] << 8 | (uint32_t)p[at + 2] << 16;
        f->type = (char)p[at + 3];
        at += 4;
        size_t width = 0;
        switch (f->type) {
            case '*': width = 0; break;
            case '1': width = 1; break;
            case '2': case 'A': width = 2; break;
            case '4': case 'B': width = 4; break;
            case '8': case 'C': case 'S': width = 8; break;
            case 'T': width = 12; break;
            case 'P': {
                if (at + 2 > size) goto fail;
                size_t length = p[at] | (size_t)p[at + 1] << 8;
                at += 2;
                if (at + length > size) goto fail;
                f->string = malloc(length + 1);
                if (!f->string) goto fail;
                memcpy(f->string, p + at, length);
                f->string[length] = 0;
                f->stringLength = length;
                at += length;
                h->count++;
                continue;
            }
            case 'F':
                width = keyIs(f, "CKS") ? 4 : keyIs(f, "SH1") ? 20 : keyIs(f, "SH2") ? 32 : keyIs(f, "SH3") ? 48 : keyIs(f, "SH5") ? 64 : 0;
                if (!width) goto fail;
                if (at + width > size) goto fail;
                at += width;
                h->count++;
                continue;
            default:
                TRACE("unknown field type '%c'\n", f->type);
                goto fail;
        }
        if (at + width > size) goto fail;
        uint64_t value = 0;
        size_t integer = f->type == 'T' ? 8 : width;
        for (size_t b = 0; b < integer; b++) value |= (uint64_t)p[at + b] << (8 * b);
        f->value = value;
        if (f->type == 'T') f->nanoseconds = le32(p + at + 8);
        at += width;
        h->count++;
    }
    if (at != size) goto fail;
    return h;
fail:
    headerFree(h);
    return NULL;
}

static int isBlob(const Field *f) { return f->type == 'A' || f->type == 'B' || f->type == 'C'; }

EXPORT int AAHeaderGetFieldBlob(void *header, uint32_t i, uint64_t *size, uint64_t *offset) {
    const Header *h = header;
    if (!h || i >= h->count || !isBlob(&h->fields[i])) return -1;
    uint64_t pos = 0;
    for (uint32_t j = 0; j < i; ++j) {
        if (!isBlob(&h->fields[j])) continue;
        if (h->fields[j].value > UINT64_MAX - pos) return -1;
        pos += h->fields[j].value;
    }
    if (size) *size = h->fields[i].value;
    if (offset) *offset = pos;
    return 0;
}

/* ---------------------------------------------------------------- archive streams */

typedef struct ArchiveStream ArchiveStream;
struct ArchiveStream {
    /* decoding */
    int (*readHeader)(ArchiveStream *s, Header **header);
    /* writing */
    int (*writeHeader)(ArchiveStream *s, const Header *header);
    int (*writeBlob)(ArchiveStream *s, const Field *field, const void *data, size_t size);
    int (*close)(ArchiveStream *s);
};

typedef struct {
    ArchiveStream base;
    ByteStream *source;
    uint64_t pendingBlobBytes;   /* blob data of the last header not consumed yet */
    /* A caller owns the header and may release it before reading data. */
    struct BlobSlice { uint32_t key; uint64_t remaining; } *blobs;
    uint32_t nextBlob, blobCount, capacity;
    int failed;
} DecodeStream;

static int skipBytes(ByteStream *s, uint64_t count) {
    unsigned char buffer[65536];
    while (count) {
        size_t take = count > sizeof buffer ? sizeof buffer : (size_t)count;
        if (readFully(s, buffer, take) != (ssize_t)take) return -1;
        count -= take;
    }
    return 0;
}

static int decodeReadHeader(ArchiveStream *s, Header **out) {
    DecodeStream *d = (DecodeStream *)s;
    *out = NULL;
    if (d->failed) return -1;
    if (d->pendingBlobBytes && skipBytes(d->source, d->pendingBlobBytes) < 0) { d->failed = 1; return -1; }
    d->pendingBlobBytes = 0;
    d->nextBlob = d->blobCount = 0;
    unsigned char start[6];
    ssize_t n = readFully(d->source, start, 6);
    if (n == 0) return 0;
    if (n != 6 || (memcmp(start, "AA01", 4) && memcmp(start, "YAA1", 4))) { TRACE("not an Apple Archive header\n"); d->failed = 1; return -1; }
    size_t size = start[4] | (size_t)start[5] << 8;
    if (size < 6) { d->failed = 1; return -1; }
    unsigned char *fields = malloc(size - 6 + 1);
    if (!fields || readFully(d->source, fields, size - 6) != (ssize_t)(size - 6)) { free(fields); d->failed = 1; return -1; }
    Header *h = parseHeader(fields, size - 6);
    free(fields);
    if (!h) { TRACE("malformed header\n"); d->failed = 1; return -1; }
    for (uint32_t i = 0; i < h->count; ++i) {
        const Field *f = &h->fields[i];
        if (!isBlob(f)) continue;
        if (f->value > UINT64_MAX - d->pendingBlobBytes) {
            headerFree(h); d->failed = 1; return -1;
        }
        if (d->blobCount == d->capacity) {
            uint32_t capacity = d->capacity ? 2 * d->capacity : 4;
            struct BlobSlice *grown = realloc(d->blobs, capacity * sizeof *grown);
            if (!grown) { headerFree(h); d->failed = 1; return -1; }
            d->blobs = grown;
            d->capacity = capacity;
        }
        d->blobs[d->blobCount++] = (struct BlobSlice){f->key, f->value};
        d->pendingBlobBytes += f->value;
    }
    *out = h;
    return 1;
}

static int decodeClose(ArchiveStream *s) {
    free(((DecodeStream *)s)->blobs);
    free(s);
    return 0;
}

EXPORT int AAArchiveStreamReadBlob(void *s, uint32_t key, void *buf, size_t nbyte) {
    DecodeStream *d = s;
    if (!d || d->base.readHeader != decodeReadHeader || d->failed ||
        (!buf && nbyte) || nbyte > SIZE_MAX / 2) return -1;
    key &= 0xffffff;
    uint32_t i = d->nextBlob;
    uint64_t skip = 0;
    while (i < d->blobCount && d->blobs[i].key != key) {
        skip += d->blobs[i++].remaining;
    }
    /* Reject an invalid request before consuming any bytes. */
    if (i == d->blobCount || nbyte > d->blobs[i].remaining) return -1;
    if (skipBytes(d->source, skip) < 0 ||
        readFully(d->source, buf, nbyte) != (ssize_t)nbyte) {
        d->failed = 1;
        return -1;
    }
    d->pendingBlobBytes -= skip + nbyte;
    d->blobs[i].remaining -= nbyte;
    d->nextBlob = d->blobs[i].remaining ? i : i + 1;
    return 0;
}

EXPORT void *AADecodeArchiveInputStreamOpen(void *stream, void *msg_data, void *msg_proc, uint64_t flags, int n_threads) {
    (void)msg_data; (void)msg_proc; (void)flags; (void)n_threads;
    if (!stream) return NULL;
    DecodeStream *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    d->base.readHeader = decodeReadHeader; d->base.close = decodeClose; d->source = stream;
    return d;
}

EXPORT int AAArchiveStreamReadHeader(void *s, void **header) {
    ArchiveStream *a = s;
    if (!a || !a->readHeader || !header) return -1;
    return a->readHeader(a, (Header **)header);
}

/* Extraction into a directory. */
typedef struct {
    ArchiveStream base;
    char *root;
    int fd;               /* the regular file being written, or -1 */
    char *path;           /* its full path */
    uint64_t mode, mtime; uint32_t mtimeNanoseconds; int hasMode, hasTime;
    int failed;
    uint64_t entries;
} ExtractStream;

/* Relative, without "..", empty or absolute components: stays inside the target directory. */
static int safePath(const char *path) {
    if (!path || path[0] == '/' || path[0] == '\\') return 0;
    const char *p = path;
    while (*p) {
        const char *end = p;
        while (*end && *end != '/') end++;
        size_t length = (size_t)(end - p);
        if (length == 2 && p[0] == '.' && p[1] == '.') return 0;
        if (memchr(p, '\\', length) || memchr(p, ':', length)) return 0;
        p = *end ? end + 1 : end;
    }
    return 1;
}

static int makeParents(char *path) {
    for (char *p = path + 1; *p; p++) {
        if (*p != '/') continue;
        *p = 0;
        int status = mkdir(path, 0755);
        *p = '/';
        if (status < 0 && errno != EEXIST) return -1;
    }
    return 0;
}

static void applyAttributes(ExtractStream *e, const char *path, int isLink) {
    if (isLink) return;
    if (e->hasMode) chmod(path, (mode_t)(e->mode & 07777));
    if (e->hasTime) {
        struct timeval times[2];
        times[0].tv_sec = times[1].tv_sec = (time_t)e->mtime;
        times[0].tv_usec = times[1].tv_usec = (suseconds_t)(e->mtimeNanoseconds / 1000);
        utimes(path, times);
    }
}

static void finishFile(ExtractStream *e) {
    if (e->fd >= 0) {
        close(e->fd);
        e->fd = -1;
        applyAttributes(e, e->path, 0);
    }
    free(e->path);
    e->path = NULL;
}

static int extractWriteHeader(ArchiveStream *s, const Header *h) {
    ExtractStream *e = (ExtractStream *)s;
    finishFile(e);
    if (e->failed) return -1;
    const Field *type = findField(h, "TYP"), *path = findField(h, "PAT");
    if (!type) return 0; /* metadata-only entry */
    const char *relative = path && path->string ? path->string : "";
    if (relative[0] && !safePath(relative)) { TRACE("unsafe entry path %s refused\n", relative); e->failed = 1; return -1; }
    size_t length = strlen(e->root) + 1 + strlen(relative) + 1;
    char *full = malloc(length);
    if (!full) return -1;
    snprintf(full, length, "%s%s%s", e->root, relative[0] ? "/" : "", relative);
    const Field *mode = findField(h, "MOD"), *time = findField(h, "MTM");
    e->hasMode = mode != NULL; e->mode = mode ? mode->value : 0;
    e->hasTime = time != NULL; e->mtime = time ? time->value : 0; e->mtimeNanoseconds = time ? time->nanoseconds : 0;
    int status = 0;
    switch ((char)type->value) {
        case 'D':
            makeParents(full);
            if (mkdir(full, 0755) < 0 && errno != EEXIST) status = -1;
            else applyAttributes(e, full, 0);
            free(full);
            break;
        case 'F':
            makeParents(full);
            e->fd = open(full, O_WRONLY | O_CREAT | O_TRUNC, 0644);
            if (e->fd < 0) { status = -1; free(full); }
            else e->path = full;
            break;
        case 'L': {
            const Field *link = findField(h, "LNK");
            makeParents(full);
            unlink(full);
            if (!link || !link->string || symlink(link->string, full) < 0) {
                TRACE("symbolic link %s -> %s not created: %s\n", relative, link && link->string ? link->string : "?", strerror(errno));
            }
            free(full);
            break;
        }
        default:
            TRACE("entry %s of type %c skipped\n", relative, (char)type->value);
            free(full);
            break;
    }
    if (status < 0) { TRACE("extracting %s failed: %s\n", relative, strerror(errno)); e->failed = 1; return -1; }
    e->entries++;
    return 0;
}

static int extractWriteBlob(ArchiveStream *s, const Field *field, const void *data, size_t size) {
    ExtractStream *e = (ExtractStream *)s;
    if (e->failed) return -1;
    if (!keyIs(field, "DAT") || e->fd < 0) return 0; /* extended attributes and the like have no place here */
    const char *p = data;
    while (size) {
        ssize_t n = write(e->fd, p, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { e->failed = 1; return -1; }
        p += n; size -= (size_t)n;
    }
    return 0;
}

static int extractClose(ArchiveStream *s) {
    ExtractStream *e = (ExtractStream *)s;
    finishFile(e);
    int result = e->failed ? -1 : 0;
    TRACE("extraction into %s: %llu entries%s\n", e->root, (unsigned long long)e->entries, e->failed ? " (failed)" : "");
    free(e->root);
    free(e);
    return result;
}

EXPORT void *AAExtractArchiveOutputStreamOpen(const char *dir, void *msg_data, void *msg_proc, uint64_t flags, int n_threads) {
    (void)msg_data; (void)msg_proc; (void)flags; (void)n_threads;
    if (!dir) return NULL;
    struct stat info;
    if (stat(dir, &info) < 0 || !S_ISDIR(info.st_mode)) { TRACE("AAExtractArchiveOutputStreamOpen %s: not a directory\n", dir); return NULL; }
    ExtractStream *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->base.writeHeader = extractWriteHeader; e->base.writeBlob = extractWriteBlob; e->base.close = extractClose;
    e->root = strdup(dir);
    size_t length = strlen(e->root);
    while (length > 1 && e->root[length - 1] == '/') e->root[--length] = 0;
    e->fd = -1;
    TRACE("AAExtractArchiveOutputStreamOpen %s\n", dir);
    return e;
}

EXPORT ssize_t AAArchiveStreamProcess(void *istream, void *ostream, void *msg_data, void *msg_proc, uint64_t flags, int n_threads) {
    (void)msg_data; (void)msg_proc; (void)flags; (void)n_threads;
    ArchiveStream *in = istream, *out = ostream;
    if (!in || !out || !in->readHeader || !out->writeHeader) return -1;
    DecodeStream *decode = (DecodeStream *)in;
    ssize_t entries = 0;
    size_t capacity = 1 << 20;
    unsigned char *buffer = malloc(capacity);
    if (!buffer) return -1;
    for (;;) {
        Header *h = NULL;
        int status = in->readHeader(in, &h);
        if (status == 0) break;
        if (status < 0) { entries = -1; break; }
        if (out->writeHeader(out, h) < 0) { headerFree(h); entries = -1; break; }
        /* The blobs follow the header in field order. */
        decode->pendingBlobBytes = 0;
        decode->nextBlob = decode->blobCount;
        int failed = 0;
        for (uint32_t i = 0; i < h->count && !failed; i++) {
            const Field *f = &h->fields[i];
            if (!isBlob(f)) continue;
            uint64_t left = f->value;
            while (left) {
                size_t take = left > capacity ? capacity : (size_t)left;
                if (readFully(decode->source, buffer, take) != (ssize_t)take) { failed = 1; break; }
                if (out->writeBlob(out, f, buffer, take) < 0) { failed = 1; break; }
                left -= take;
            }
        }
        headerFree(h);
        if (failed) { entries = -1; break; }
        entries++;
    }
    free(buffer);
    TRACE("AAArchiveStreamProcess: %zd entries\n", entries);
    return entries;
}

EXPORT int AAArchiveStreamClose(void *s) {
    if (!s) return 0;
    ArchiveStream *a = s;
    return a->close ? a->close(a) : 0;
}

EXPORT void AAArchiveStreamCancel(void *s) {
    ArchiveStream *a = s;
    if (!a) return;
    if (a->readHeader == decodeReadHeader) ((DecodeStream *)a)->failed = 1;
    if (a->writeHeader == extractWriteHeader) ((ExtractStream *)a)->failed = 1;
}

/* ---------------------------------------------------------------- key sets */

typedef struct { uint32_t *keys; size_t count; } KeySet;

EXPORT void *AAFieldKeySetCreateWithString(const char *s) {
    if (!s) return NULL;
    KeySet *set = calloc(1, sizeof *set);
    if (!set) return NULL;
    size_t length = strlen(s);
    set->keys = calloc(length / 3 + 1, sizeof(uint32_t));
    for (const char *p = s; *p; ) {
        while (*p == ',' || *p == ' ') p++;
        if (!p[0] || !p[1] || !p[2]) break;
        set->keys[set->count++] = (uint32_t)(unsigned char)p[0] | (uint32_t)(unsigned char)p[1] << 8 | (uint32_t)(unsigned char)p[2] << 16;
        p += 3;
    }
    return set;
}

EXPORT void AAFieldKeySetDestroy(void *k) {
    KeySet *set = k;
    if (!set) return;
    free(set->keys);
    free(set);
}

/* ---------------------------------------------------------------- not implemented yet (writing archives) */

FAIL_NULL(AACompressionOutputStreamOpen, void *compressed, uint32_t algorithm, size_t block_size, uint64_t flags, int n_threads)
FAIL_NULL(AAEncodeArchiveOutputStreamOpen, void *stream, void *msg_data, void *msg_proc, uint64_t flags, int n_threads)
FAIL_NULL(AAPathListCreateWithDirectoryContents, const char *dir, const char *path, void *msg_data, void *msg_proc, uint64_t flags, int n_threads)
FAIL_INT(AAArchiveStreamWritePathList, void *s, void *path_list, uint32_t key_set_unused, const char *dir, void *msg_data, void *msg_proc, uint64_t flags, int n_threads)
EXPORT void AAPathListDestroy(void *l) { (void)l; }
