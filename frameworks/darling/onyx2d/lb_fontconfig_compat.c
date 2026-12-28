/*
 LogicBridge: FcConfigParseAndLoadFromMemory for the fontconfig Onyx2D is linked with (an older release that only
 parses files). The configuration text is written to a temporary file and parsed from there, which is what the
 newer function does without the file.
*/
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef unsigned char FcChar8;
typedef int FcBool;
typedef struct _FcConfig FcConfig;
extern FcBool FcConfigParseAndLoad(FcConfig *config, const FcChar8 *file, FcBool complain);

FcBool FcConfigParseAndLoadFromMemory(FcConfig *config, const FcChar8 *buffer, FcBool complain) {
    char path[] = "/tmp/lb-fontconfig-XXXXXX";
    int fd = mkstemp(path);
    if (fd < 0)
        return 0;
    size_t length = strlen((const char *) buffer);
    FcBool ok = write(fd, buffer, length) == (ssize_t) length;
    close(fd);
    if (ok)
        ok = FcConfigParseAndLoad(config, (const FcChar8 *) path, complain);
    unlink(path);
    return ok;
}
