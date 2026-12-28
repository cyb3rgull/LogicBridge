/*
 * Copyright (C) 2026 Darling Developers
 */
#include <objc/runtime.h>
#import "NSAssetCatalog.h"
#import "NSSVGRenderer.h"
#import <AppKit/NSAppearance.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSBitmapImageRep.h>
#import <AppKit/NSGraphicsContextFunctions.h>
#import <AppKit/NSCustomImageRep.h>
#import <AppKit/NSImage.h>
#import <AppKit/NSPDFImageRep.h>
#ifndef __ppc__ // no libcompression (OS X 10.11) in the ppc slice
#include <compression.h>
#endif /* __ppc__ */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// A compiled asset catalog is a BOM store: a big-endian header, a block index,
// named variables and B-trees. In it, FACETKEYS maps asset names to attribute
// lists (attribute 17 is the rendition identifier), KEYFORMAT lists the
// attribute order of rendition keys, APPEARANCEKEYS names appearance values,
// and RENDITIONS maps keys to "CTSI" renditions. A color rendition (layout
// 1009) carries a "COLR" record: a tag, a version, a word of which the low byte is the color space and the other
// bytes are flags (so far 0 or 1), the component count and the components as little-endian doubles. Color space codes 1 to 6 are sRGB,
// gray (gamma 2.2, two components), Display P3, extended sRGB, extended linear sRGB and extended gray (two
// components). The flags are 1 for a color that refers to a system color: the record then ends with a second
// record of the same kind (a tag, a version of 1, a name length and the name, such as "labelColor"), and the components
// are the sRGB value the name had when the catalog was compiled.
// Layout reference: the BSD-licensed libbom/libcar format headers of xcbuild; the color space codes, the flag
// and the trailing name were established from catalogs compiled from our own inputs
// (tests/fixtures/assetcatalog/Assets-colorspaces.car, whose inputs are tests/fixtures/assetcatalog/colorspaces.xcassets).
//
// Image renditions, as found in catalogs that actool compiled from our own
// images (tests/fixtures/assetcatalog):
//  - The rendition header gives flags (bits 3-4: 1 for a template image), the
//    pixel size, the scale times 100 and the pixel format: "ARGB" (premultiplied
//    BGRA bytes), "GA8 " (premultiplied gray and alpha bytes) or "PDF ".
//  - A bitmap rendition's data is a "MLEC" record: a version, the compression
//    and a length (or, when the data is in "KCBC" chunks, their count). Chunks
//    have a 20 byte header ending in the row count and the compressed length.
//    The pixels are rows of a stride that is the decoded length over the height.
//  - Compression 4 is LZFSE. Compression 1 is a run-length encoding: three
//    words (a format code, the width, the height), the offset of each row's
//    runs, and the runs: a word count, with the top bit set for a run of one
//    pixel value repeated, clear for that many pixel values.
//  - Small images are packed into shared "ZZZZPackedAsset" renditions (layout
//    1004); an image's own rendition (layout 1003) then has a link record
//    (TLV 1010, starting with the bytes "KLNI") with the frame within the
//    packed image (bottom-left origin) and the attribute/value pairs of the
//    packed rendition's key.
//  - A PDF rendition (layout 9) holds the PDF in a "DWAR" record after a flags
//    word and a length.

enum {
    AttributeAppearance = 7,
    AttributeScale = 12,
    AttributeIdentifier = 17,
    AttributeDisplayGamut = 24,
    AttributeGlyphWeight = 26,
    AttributeGlyphSize = 27,
    RenditionLayoutPDF = 9,
    RenditionLayoutData = 1000,
    RenditionLayoutInternalLink = 1003,
    RenditionLayoutPackedImage = 1004,
    RenditionLayoutColor = 1009,
    TLVUTI = 1005,
    TLVInternalLink = 1010,
    CompressionNone = 0,
    CompressionRunLength = 1,
    CompressionLZFSE = 4,
    CompressionDeepmap2 = 11,
    PixelFormatARGB = 0x41524742,
    PixelFormatGA8 = 0x47413820,
    PixelFormatPDF = 0x50444620,
    PixelFormatSVG = 0x53564720,
    PixelFormatJPEG = 0x4a504547,
    PixelFormatDATA = 0x44415441,
    MaxImageSide = 16384,
    RenditionHeaderSize = 184,
    MaxTreeDepth = 32,
};

typedef struct {
    const uint8_t *bytes;
    size_t length;
} Span;

typedef struct {
    Span file;
    Span index;
    uint32_t blockCount;
} BOMStore;

static uint32_t be32(const uint8_t *p) {
    return ((uint32_t) p[0] << 24) | ((uint32_t) p[1] << 16) | ((uint32_t) p[2] << 8) | p[3];
}

static uint16_t le16(const uint8_t *p) {
    return (uint16_t) (p[0] | (p[1] << 8));
}

static uint32_t le32(const uint8_t *p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}

static double leDouble(const uint8_t *p) {
    uint64_t bits = 0;
    for (int i = 7; i >= 0; i--)
        bits = (bits << 8) | p[i];
    double value;
    memcpy(&value, &bits, sizeof(value));
    return value;
}

static BOOL spanWithin(Span outer, size_t offset, size_t length, Span *out) {
    if (offset > outer.length || length > outer.length - offset)
        return NO;
    out->bytes = outer.bytes + offset;
    out->length = length;
    return YES;
}

static BOOL spanFrom(Span outer, size_t offset, Span *out) {
    return offset <= outer.length && spanWithin(outer, offset, outer.length - offset, out);
}

static BOOL bomOpen(Span file, BOMStore *bom) {
    Span index;
    if (file.length < 32 || memcmp(file.bytes, "BOMStore", 8) != 0)
        return NO;
    if (!spanWithin(file, be32(file.bytes + 16), be32(file.bytes + 20), &index) || index.length < 4)
        return NO;
    bom->file = file;
    bom->index = index;
    bom->blockCount = be32(index.bytes);
    if (bom->blockCount > (index.length - 4) / 8)
        bom->blockCount = (uint32_t) ((index.length - 4) / 8);
    return YES;
}

static BOOL bomBlock(const BOMStore *bom, uint32_t number, Span *out) {
    if (number >= bom->blockCount)
        return NO;
    const uint8_t *entry = bom->index.bytes + 4 + 8 * (size_t) number;
    return spanWithin(bom->file, be32(entry), be32(entry + 4), out);
}

static BOOL bomVariable(const BOMStore *bom, const char *name, Span *out) {
    Span vars;
    if (!spanFrom(bom->file, be32(bom->file.bytes + 24), &vars) || vars.length < 4)
        return NO;
    uint32_t count = be32(vars.bytes);
    size_t position = 4, nameLength = strlen(name);
    for (uint32_t i = 0; i < count && position + 5 <= vars.length; i++) {
        uint32_t block = be32(vars.bytes + position);
        size_t length = vars.bytes[position + 4];
        if (position + 5 + length > vars.length)
            return NO;
        if (length == nameLength && memcmp(vars.bytes + position + 5, name, length) == 0)
            return bomBlock(bom, block, out);
        position += 5 + length;
    }
    return NO;
}

typedef void (*LeafHandler)(Span key, Span value, void *context);

// Calls the handler for every entry of a tree's leaves, in order: down the first child of each inner node to
// the first leaf, then along the leaves' forward links. An inner node's own count is not used. A chain that loops
// or runs through overlapping blocks is cut off: a walk makes at most as many leaf visits as the store has blocks,
// and reads at most one entry per 8 bytes of the file, which a well-formed tree stays under.
static void bomWalk(const BOMStore *bom, uint32_t node, LeafHandler handler, void *context) {
    Span n;
    for (int depth = 0;; depth++) {
        if (depth > MaxTreeDepth || !bomBlock(bom, node, &n) || n.length < 12)
            return;
        if ((n.bytes[0] << 8 | n.bytes[1]) != 0)
            break;
        if (n.length < 20)
            return;
        node = be32(n.bytes + 12);
    }
    size_t budget = bom->file.length / 8;
    for (uint32_t visits = 0; visits < bom->blockCount && budget > 0; visits++) {
        size_t count = n.bytes[2] << 8 | n.bytes[3];
        if (count > (n.length - 12) / 8)
            count = (n.length - 12) / 8;
        if (count > budget)
            count = budget;
        budget -= count;
        for (size_t i = 0; i < count; i++) {
            const uint8_t *entry = n.bytes + 12 + 8 * i;
            Span key, value;
            if (bomBlock(bom, be32(entry + 4), &key) && bomBlock(bom, be32(entry), &value))
                handler(key, value, context);
        }
        uint32_t forward = be32(n.bytes + 4);
        if (forward == 0 || !bomBlock(bom, forward, &n) || n.length < 12 || (n.bytes[0] << 8 | n.bytes[1]) == 0)
            return;
    }
}

static BOOL bomTree(const BOMStore *bom, const char *name, LeafHandler handler, void *context) {
    Span tree;
    if (!bomVariable(bom, name, &tree) || tree.length < 12 || memcmp(tree.bytes, "tree", 4) != 0)
        return NO;
    bomWalk(bom, be32(tree.bytes + 8), handler, context);
    return YES;
}


@implementation NSAssetCatalogColor
- (void) dealloc {
    [systemColorName release];
    [super dealloc];
}
@end

// A record this reader does not decode leaves a color with only such records not found (nil), like an absent name.
// Logged once per (color space code, flags, component count) as stored; no meaning is attached to an unknown one.
static void noteSkippedColorRecord(uint32_t space, uint32_t flags, uint32_t count) {
    static NSMutableSet *noted = nil;
    NSNumber *kind = [NSNumber numberWithUnsignedLongLong: ((unsigned long long) (space | flags << 8) << 32) | count];
    @synchronized([NSAssetCatalogColor class]) {
        if (noted == nil)
            noted = [[NSMutableSet alloc] init];
        if ([noted containsObject: kind])
            return;
        [noted addObject: kind];
    }
    NSLog(@"AppKit: asset catalog: a color record with color space code %u, flags %u and %u components is not supported; "
           "a named color with only such records is not found",
          space, flags, count);
}

enum { ColorFlagSystemReference = 1 };

// The name of the system color that a record ends with (see the layout above); nil if the trailer is malformed
// (a tag or version other than the ones seen, no name, a name past the end or with a NUL in it).
static NSString *systemColorNameOfRecord(Span trailer) {
    if (trailer.length < 12 || memcmp(trailer.bytes, "RLOC", 4) != 0 || le32(trailer.bytes + 4) != 1)
        return nil;
    size_t length = le32(trailer.bytes + 8);
    if (length == 0 || length > trailer.length - 12 || memchr(trailer.bytes + 12, 0, length) != NULL)
        return nil;
    return [[[NSString alloc] initWithBytes: trailer.bytes + 12 length: length encoding: NSUTF8StringEncoding] autorelease];
}

static NSAssetCatalogColor *colorFromRecord(Span record, BOOL dark) {
    if (record.length < 16 || memcmp(record.bytes, "RLOC", 4) != 0)
        return nil;
    uint32_t space = le32(record.bytes + 8) & 0xff;
    uint32_t flags = (le32(record.bytes + 8) >> 8) & 0xffffff;
    uint32_t count = le32(record.bytes + 12);
    if (count == 0 || count > 4 || count > (record.length - 16) / 8)
        return nil;
    BOOL gray = space == NSAssetCatalogColorSpaceGrayGamma22 || space == NSAssetCatalogColorSpaceExtendedGray;
    BOOL rgb = space == NSAssetCatalogColorSpaceSRGB || space == NSAssetCatalogColorSpaceDisplayP3 ||
               space == NSAssetCatalogColorSpaceExtendedSRGB || space == NSAssetCatalogColorSpaceExtendedLinearSRGB;
    NSString *systemName = nil;
    if (flags == ColorFlagSystemReference) {
        Span trailer;
        if (spanFrom(record, 16 + 8 * (size_t) count, &trailer))
            systemName = systemColorNameOfRecord(trailer);
    }
    BOOL shapeKnown = gray ? count == 2 : (rgb && count == 4);
    BOOL flagsKnown = flags == 0 || (flags == ColorFlagSystemReference && systemName != nil);
    if (!shapeKnown || !flagsKnown) {
        noteSkippedColorRecord(space, flags, count);
        return nil;
    }

    NSAssetCatalogColor *color = [[[NSAssetCatalogColor alloc] init] autorelease];
    color->colorSpace = space;
    color->dark = dark;
    color->componentCount = count;
    color->systemColorName = [systemName copy];
    for (uint32_t i = 0; i < count; i++)
        color->components[i] = leDouble(record.bytes + 16 + 8 * i);
    return color;
}

// name -> NSArray of NSAssetCatalogColor (empty if the file isn't a readable catalog).
// the default appearance's value first
static NSInteger compareDefaultFirst(id a, id b, void *context) {
    BOOL darkA = ((NSAssetCatalogColor *) a)->dark, darkB = ((NSAssetCatalogColor *) b)->dark;
    return darkA == darkB ? NSOrderedSame : (darkA ? NSOrderedDescending : NSOrderedAscending);
}

// What the leaves of the trees fill in while the catalog's colors are read.
struct ColorParse {
    NSMutableSet *darkAppearances;
    NSMutableDictionary *byIdentifier;
    NSMutableDictionary *gamuts;
    NSMutableDictionary *colors;
    long appearanceSlot, identifierSlot, gamutSlot;
};

static void darkAppearanceLeaf(Span key, Span value, void *context) {
    struct ColorParse *p = context;
    if (value.length >= 2 && key.length >= 4 && memmem(key.bytes, key.length, "Dark", 4) != NULL)
        [p->darkAppearances addObject: [NSNumber numberWithUnsignedShort: le16(value.bytes)]];
}

static void colorRenditionLeaf(Span key, Span value, void *context) {
    struct ColorParse *p = context;
    size_t slots = key.length / 2;
    if ((size_t) p->identifierSlot >= slots || value.length < RenditionHeaderSize || memcmp(value.bytes, "ISTC", 4) != 0 ||
        le16(value.bytes + 36) != RenditionLayoutColor)
        return;
    Span record;
    if (!spanFrom(value, RenditionHeaderSize + (size_t) le32(value.bytes + 168), &record))
        return;
    BOOL dark = p->appearanceSlot >= 0 && (size_t) p->appearanceSlot < slots &&
                [p->darkAppearances containsObject: [NSNumber numberWithUnsignedShort: le16(key.bytes + 2 * p->appearanceSlot)]];
    NSAssetCatalogColor *color = colorFromRecord(record, dark);
    if (color == nil)
        return;
    uint16_t gamut = (p->gamutSlot >= 0 && (size_t) p->gamutSlot < slots) ? le16(key.bytes + 2 * p->gamutSlot) : 0;
    NSNumber *identifier = [NSNumber numberWithUnsignedShort: le16(key.bytes + 2 * p->identifierSlot)];
    NSMutableArray *values = [p->byIdentifier objectForKey: identifier];
    if (values == nil) {
        values = [NSMutableArray array];
        [p->byIdentifier setObject: values forKey: identifier];
    }
    NSNumber *variant = [NSNumber numberWithUnsignedLong: (unsigned long) [identifier unsignedShortValue] * 2 + dark];
    for (NSUInteger i = 0; i < [values count]; i++) {
        if (((NSAssetCatalogColor *) [values objectAtIndex: i])->dark != dark)
            continue;
        if (gamut < [[p->gamuts objectForKey: variant] unsignedShortValue]) {
            [values replaceObjectAtIndex: i withObject: color];
            [p->gamuts setObject: [NSNumber numberWithUnsignedShort: gamut] forKey: variant];
        }
        return;
    }
    [values addObject: color];
    [p->gamuts setObject: [NSNumber numberWithUnsignedShort: gamut] forKey: variant];
}

static void colorFacetLeaf(Span key, Span value, void *context) {
    struct ColorParse *p = context;
    if (value.length < 6)
        return;
    size_t count = le16(value.bytes + 4);
    if (count > (value.length - 6) / 4)
        return;
    for (size_t i = 0; i < count; i++) {
        const uint8_t *pair = value.bytes + 6 + 4 * i;
        if (le16(pair) != AttributeIdentifier)
            continue;
        NSArray *values = [p->byIdentifier objectForKey: [NSNumber numberWithUnsignedShort: le16(pair + 2)]];
        NSString *name = [[[NSString alloc] initWithBytes: key.bytes length: key.length encoding: NSUTF8StringEncoding] autorelease];
        if ([values count] == 0 || name == nil)
            continue;
        // The default appearance's value first.
        NSArray *sorted = [values sortedArrayUsingFunction: compareDefaultFirst context: NULL];
        [p->colors setObject: sorted forKey: name];
    }
}

static NSDictionary *parseCatalogColors(NSData *data) {
    BOMStore bom;
    NSMutableDictionary *colors = [NSMutableDictionary dictionary];
    if (!bomOpen((Span) { [data bytes], [data length] }, &bom))
        return colors;

    Span keyFormat;
    if (!bomVariable(&bom, "KEYFORMAT", &keyFormat) || keyFormat.length < 12 || memcmp(keyFormat.bytes, "tmfk", 4) != 0)
        return colors;
    uint32_t attributeCount = le32(keyFormat.bytes + 8);
    if (attributeCount > (keyFormat.length - 12) / 4)
        return colors;
    long appearanceSlot = -1, identifierSlot = -1, gamutSlot = -1;
    for (uint32_t i = 0; i < attributeCount; i++) {
        uint32_t attribute = le32(keyFormat.bytes + 12 + 4 * i);
        if (attribute == AttributeAppearance) appearanceSlot = i;
        if (attribute == AttributeIdentifier) identifierSlot = i;
        if (attribute == AttributeDisplayGamut) gamutSlot = i;
    }
    if (identifierSlot < 0)
        return colors;

    NSMutableSet *darkAppearances = [NSMutableSet set];
    struct ColorParse parse = {darkAppearances, nil, nil, colors, appearanceSlot, identifierSlot, gamutSlot};
    bomTree(&bom, "APPEARANCEKEYS", darkAppearanceLeaf, &parse);

    // identifier -> [default appearance value, dark value]; where a catalog has several gamut variants of
    // one appearance the standard gamut wins.
    NSMutableDictionary *byIdentifier = [NSMutableDictionary dictionary];
    NSMutableDictionary *gamuts = [NSMutableDictionary dictionary];
    parse.byIdentifier = byIdentifier;
    parse.gamuts = gamuts;
    bomTree(&bom, "RENDITIONS", colorRenditionLeaf, &parse);

    bomTree(&bom, "FACETKEYS", colorFacetLeaf, &parse);
    return colors;
}

// Decodes an LZFSE stream; the size of the decoded data, 0 on failure.
// LogicBridge: Apple's open-source LZFSE decoder (github.com/lzfse/lzfse, BSD 3-clause; work/apple/lzfse) is built into
// AppKit (darling/appkit/lb_lzfse.c), because this prefix's libcompression knows zlib only. A stream that needs more room
// than `capacity` is a failure (the decoder then answers `capacity`; callers pass a bound that is never reached exactly).
extern size_t lzfse_decode_buffer(uint8_t *dst_buffer, size_t dst_size, const uint8_t *src_buffer, size_t src_size, void *scratch_buffer);
static size_t decodeLZFSE(void *destination, size_t capacity, const void *source, size_t length) {
    if (capacity == 0 || length == 0)
        return 0;
    size_t produced = lzfse_decode_buffer(destination, capacity, source, length, NULL);
    return produced >= capacity ? 0 : produced;
}

// The SVG document of a vector rendition's payload: plain text, or LZFSE compressed ("bvx").
static NSData *svgDocument(Span payload) {
    if (payload.length >= 4 && memcmp(payload.bytes, "bvx", 3) == 0) {
        size_t expected = payload.length >= 8 ? le32(payload.bytes + 4) : 0;
        if (expected == 0 || expected > 16 * 1024 * 1024)
            expected = 65536;
        // LogicBridge: one byte more than the document has: decodeLZFSE takes a full buffer for a truncated result, so with
        // the exact size every compressed symbol was refused and the catalog's black bitmap of it was used instead of a
        // template image (Logic's own symbols, such as the browser's knob).
        NSMutableData *decoded = [NSMutableData dataWithLength: expected + 1];
        size_t produced = decodeLZFSE([decoded mutableBytes], expected + 1, payload.bytes, payload.length);
        if (produced == 0)
            return nil;
        [decoded setLength: produced];
        return decoded;
    }
    return [NSData dataWithBytes: payload.bytes length: payload.length];
}

// One rendition of an image: its key (attribute values in KEYFORMAT order) and value.
@interface NSAssetCatalogRendition : NSObject {
@public
    Span key;
    Span value;
}
@end

static NSInteger compareRenditionSizes(id a, id b, void *context) {
    uint32_t sa = le32(((NSAssetCatalogRendition *) a)->value.bytes + 20);
    uint32_t sb = le32(((NSAssetCatalogRendition *) b)->value.bytes + 20);
    return sa < sb ? NSOrderedAscending : sa > sb ? NSOrderedDescending : NSOrderedSame;
}

@implementation NSAssetCatalogRendition
@end

typedef struct {
    long slots[32]; // attribute -> key slot, -1 if absent
} KeyFormat;

static BOOL readKeyFormat(const BOMStore *bom, KeyFormat *format) {
    Span keyFormat;
    for (int i = 0; i < 32; i++)
        format->slots[i] = -1;
    if (!bomVariable(bom, "KEYFORMAT", &keyFormat) || keyFormat.length < 12 || memcmp(keyFormat.bytes, "tmfk", 4) != 0)
        return NO;
    uint32_t count = le32(keyFormat.bytes + 8);
    if (count > (keyFormat.length - 12) / 4)
        return NO;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t attribute = le32(keyFormat.bytes + 12 + 4 * i);
        if (attribute < 32)
            format->slots[attribute] = i;
    }
    return YES;
}

static uint16_t keyAttribute(const KeyFormat *format, Span key, unsigned attribute) {
    long slot = attribute < 32 ? format->slots[attribute] : -1;
    if (slot < 0 || (size_t) slot >= key.length / 2)
        return 0;
    return le16(key.bytes + 2 * slot);
}

// The TLV entry of the given tag in a rendition, between the header and the data.
static BOOL renditionTLV(Span rendition, uint32_t tag, Span *out) {
    Span tlv;
    if (!spanWithin(rendition, RenditionHeaderSize, le32(rendition.bytes + 168), &tlv))
        return NO;
    size_t position = 0;
    while (position + 8 <= tlv.length) {
        uint32_t entryTag = le32(tlv.bytes + position), length = le32(tlv.bytes + position + 4);
        if (length > tlv.length - position - 8)
            return NO;
        if (entryTag == tag)
            return spanWithin(tlv, position + 8, length, out);
        position += 8 + length;
    }
    return NO;
}

static BOOL renditionData(Span rendition, Span *out) {
    Span tlv;
    if (!spanWithin(rendition, RenditionHeaderSize, le32(rendition.bytes + 168), &tlv))
        return NO;
    return spanFrom(rendition, RenditionHeaderSize + tlv.length, out);
}

static size_t bytesPerPixel(uint32_t pixelFormat) {
    return pixelFormat == PixelFormatARGB ? 4 : pixelFormat == PixelFormatGA8 ? 2 : 0;
}

// Run-length encoded rows into rows of width * pixelSize bytes.
static NSMutableData *decodeRunLength(Span data, size_t pixelSize, uint32_t width, uint32_t height) {
    if (data.length < 12 || le32(data.bytes + 4) != width || le32(data.bytes + 8) != height ||
        (size_t) height > (data.length - 12) / 4)
        return nil;
    size_t stride = (size_t) width * pixelSize;
    NSMutableData *result = [NSMutableData dataWithLength: stride * height];
    uint8_t *pixels = [result mutableBytes];
    for (uint32_t row = 0; row < height; row++) {
        size_t position = le32(data.bytes + 12 + 4 * (size_t) row);
        uint8_t *out = pixels + stride * row;
        size_t filled = 0;
        while (filled < width) {
            if (position + 4 > data.length)
                return nil;
            uint32_t word = le32(data.bytes + position);
            size_t count = word & 0x7fffffff;
            BOOL repeat = (word & 0x80000000) != 0;
            position += 4;
            if (count == 0 || count > width - filled)
                return nil;
            size_t length = repeat ? pixelSize : count * pixelSize;
            if (position + length > data.length)
                return nil;
            if (repeat) {
                for (size_t i = 0; i < count; i++)
                    memcpy(out + (filled + i) * pixelSize, data.bytes + position, pixelSize);
            } else {
                memcpy(out + filled * pixelSize, data.bytes + position, length);
            }
            position += length;
            filled += count;
        }
    }
    return result;
}

static BOOL appendLZFSE(NSMutableData *output, Span input, size_t expected) {
    if (expected == 0 || expected > (size_t) MaxImageSide * MaxImageSide * 4)
        return NO;
    // One byte more than expected: the decoder answers a full buffer for "did not fit", and data that fills the
    // expected size exactly (the packed artwork of an appearance catalog does) must not be taken for that.
    size_t start = [output length];
    [output setLength: start + expected + 1];
    size_t produced = decodeLZFSE((uint8_t *) [output mutableBytes] + start, expected + 1, input.bytes, input.length);
    [output setLength: start + produced];
    return produced > 0;
}

// ---------------------------------------------------------------------------------------------------------------------
// "deepmap2" bitmap compression (MLEC compression 11), as CoreUI of macOS 11 and later writes it. LogicBridge: the format
// knowledge and the decoding steps are ported from car-unpacker-py (https://github.com/xiongnemo/car-unpacker-py, MIT
// license, Copyright (c) 2026; a copy is in work/apple/car-unpacker-py) and were checked against Logic Pro 12.3.1's
// catalogs (all four forms below occur there). After 16 bytes the body holds "dmp2", a decode type (1 raw, 2 default,
// 3 lossless, 4 palette), a version, a predictor byte, a pixel format (1 gray, 2 gray+alpha, 3 BGR, 4 BGRA), width and
// height (16 bit each), for a palette its size, type and entries, and then one or more bands: a 32 bit length and an
// LZFSE stream each. The result is in the rendition's own layout (premultiplied BGRA, or gray and alpha), rows top first.
// Not decoded: 16 bit wide-gamut pixels (format 20, the "RGBW" renditions; the standard-gamut rendition is used instead).

static inline uint8_t dm2Clamp(int v) { return v < 0 ? 0 : v > 255 ? 255 : (uint8_t) v; }

// One row of predicted values back to plain values (three values per pixel; `up` is the row above or NULL).
static void dm2Unpredict(int type, const int16_t *data, const int16_t *up, int16_t *out, size_t count) {
    const size_t stride = 3;
    size_t head = count < stride ? count : stride;
    switch (type) {
    case 1: // per pixel, the left or the upper neighbour, whichever the first value's gradient picks
        for (size_t i = 0; i < head; i++) out[i] = (int16_t) (data[i] + (up ? up[i] : 0));
        for (size_t i = stride; i < count; i += stride) {
            int left0 = out[i - stride], up0 = up ? up[i] : 0, upLeft0 = up ? up[i - stride] : 0;
            int predicted = abs(up0 - upLeft0) <= abs(left0 - upLeft0) ? left0 : up0;
            int useLeft = predicted == left0;
            for (size_t o = 0; o < stride && i + o < count; o++)
                out[i + o] = (int16_t) (data[i + o] + (useLeft ? out[i + o - stride] : (up ? up[i + o] : 0)));
        }
        break;
    case 2: // left
        for (size_t i = 0; i < head; i++) out[i] = data[i];
        for (size_t i = stride; i < count; i++) out[i] = (int16_t) (data[i] + out[i - stride]);
        break;
    case 3: // up
        for (size_t i = 0; i < count; i++) out[i] = (int16_t) (data[i] + (up ? up[i] : 0));
        break;
    case 4: // mean of left and up
        for (size_t i = 0; i < head; i++) out[i] = (int16_t) (data[i] + (up ? up[i] : 0));
        for (size_t i = stride; i < count; i++)
            out[i] = (int16_t) (data[i] + (out[i - stride] + (up ? up[i] : 0) + 1) / 2);
        break;
    default:
        memcpy(out, data, count * sizeof(int16_t));
        break;
    }
}

// A band of the default form: [alpha plane] [a predictor per row] [high bytes] [low bytes] of zigzag-coded 16 bit values,
// one per pixel for gray and three (Y, Co, Cg) for colour. The rows it holds, 0 if it is not well-formed.
static uint32_t dm2DefaultBand(const uint8_t *dec, size_t length, uint32_t width, int format, int chromaScale, uint8_t *out,
                               size_t outPixelSize, uint32_t maxRows) {
    const int hasAlpha = format == 2 || format == 4, isColor = format == 3 || format == 4, components = isColor ? 3 : 1;
    const size_t perRow = (size_t) width * ((hasAlpha ? 1 : 0) + components * 2) + 1;
    const uint32_t rows = (uint32_t) (length / perRow);
    if (rows == 0 || rows > maxRows)
        return 0;
    const size_t pixelCount = (size_t) width * rows, alphaSize = hasAlpha ? pixelCount : 0, split = pixelCount * components;
    const uint8_t *alpha = dec, *predictors = dec + alphaSize, *high = predictors + rows, *low = high + split;
    const size_t count = (size_t) width * 3;
    int16_t *buffers = malloc(count * 3 * sizeof(int16_t));
    if (buffers == NULL)
        return 0;
    int16_t *data = buffers, *current = buffers + count, *previous = buffers + 2 * count;
    BOOL havePrevious = NO;
    for (uint32_t row = 0; row < rows; row++) {
        const uint8_t *highRow = high + (size_t) row * width * components, *lowRow = low + (size_t) row * width * components;
        if (isColor) {
            for (size_t i = 0; i < count; i++) {
                unsigned combined = lowRow[i] | ((unsigned) highRow[i] << 8);
                int magnitude = (int) (combined >> 1);
                data[i] = (int16_t) ((combined & 1) ? -magnitude : magnitude);
            }
        } else {
            for (size_t px = 0; px < width; px++) {
                unsigned combined = lowRow[px] | ((unsigned) highRow[px] << 8);
                int magnitude = (int) (combined >> 1);
                data[px * 3] = (int16_t) ((combined & 1) ? -magnitude : magnitude);
                data[px * 3 + 1] = data[px * 3 + 2] = 0;
            }
        }
        dm2Unpredict(predictors[row], data, havePrevious ? previous : NULL, current, count);
        uint8_t *target = out + (size_t) row * width * outPixelSize;
        for (size_t px = 0; px < width; px++, target += outPixelSize) {
            const int y = current[px * 3];
            const uint8_t a = hasAlpha ? alpha[(size_t) row * width + px] : 0xFF;
            if (!isColor) {
                if (outPixelSize == 2) { target[0] = (uint8_t) y; target[1] = a; }
                else { target[0] = target[1] = target[2] = (uint8_t) y; target[3] = a; }
            } else {
                const int co = current[px * 3 + 1] * (1 << chromaScale), cg = current[px * 3 + 2] * (1 << chromaScale);
                const int temp = y - cg / 2;
                const uint8_t first = dm2Clamp(temp + co - co / 2), second = dm2Clamp(temp + cg), third = dm2Clamp(temp - co / 2);
                if (outPixelSize == 4) { target[0] = first; target[1] = second; target[2] = third; target[3] = a; }
                else { target[0] = second; target[1] = a; }
            }
        }
        int16_t *swap = previous; previous = current; current = swap;
        havePrevious = YES;
    }
    free(buffers);
    return rows;
}

static NSMutableData *decodeDeepmap2(Span body, size_t pixelSize, uint32_t width, uint32_t height) {
    size_t at = 0;
    while (at + 4 <= body.length && at <= 64 && memcmp(body.bytes + at, "dmp2", 4) != 0)
        at++;
    if (at + 12 > body.length || memcmp(body.bytes + at, "dmp2", 4) != 0)
        return nil;
    const uint8_t *header = body.bytes + at;
    const int type = header[4], version = header[5], format = header[7];
    const uint32_t headerWidth = le16(header + 8), headerHeight = le16(header + 10);
    size_t headerSize = 12;
    uint32_t paletteSize = 0, paletteType = 0;
    const uint8_t *palette = NULL;
    if (type == 4) {
        if (at + 16 > body.length)
            return nil;
        paletteSize = le16(header + 12);
        paletteType = le16(header + 14);
        headerSize = 16 + (size_t) paletteSize * 4;
        palette = header + 16;
    }
    if (headerWidth != width || at + headerSize > body.length || format < 1 || format > 4)
        return nil;                    // 16 bit pixels (format 20) and tiles of another width are not decoded
    (void) headerHeight;               // bands are counted; a header height that wraps at 65536 is not relied on
    const size_t formatSize = (size_t) format;      // 1 gray, 2 gray+alpha, 3 BGR, 4 BGRA: also their byte counts
    NSMutableData *result = [NSMutableData dataWithLength: (size_t) width * height * pixelSize];
    uint8_t *out = [result mutableBytes];
    const size_t bound = (size_t) width * height * 7 + height + 4096;
    uint8_t *scratch = malloc(bound);
    if (scratch == NULL)
        return nil;
    uint32_t row = 0;
    size_t cursor = at + headerSize;
    BOOL ok = YES;
    while (ok && row < height && cursor + 4 <= body.length) {
        const uint32_t streamSize = le32(body.bytes + cursor);
        if (streamSize == 0 || cursor + 4 + streamSize > body.length)
            break;
        const uint8_t *stream = body.bytes + cursor + 4;
        cursor += 4 + streamSize;
        size_t length;
        const uint8_t *dec;
        if (type == 1) { dec = stream; length = streamSize; }
        else { length = decodeLZFSE(scratch, bound, stream, streamSize); dec = scratch; }
        if (length == 0) { ok = NO; break; }
        uint8_t *target = out + (size_t) row * width * pixelSize;
        uint32_t rows = 0;
        if (type == 2) {
            rows = dm2DefaultBand(dec, length, width, format, version != 0 ? 1 : 0, target, pixelSize, height - row);
        } else if (type == 1 || type == 3) {
            rows = (uint32_t) (length / ((size_t) width * formatSize));
            if (rows > height - row) rows = height - row;
            for (size_t i = 0; i < (size_t) width * rows; i++) {
                const uint8_t *source = dec + i * formatSize;
                uint8_t *pixel = target + i * pixelSize;
                if (pixelSize == 4) {
                    if (format >= 3) { pixel[0] = source[0]; pixel[1] = source[1]; pixel[2] = source[2]; pixel[3] = format == 4 ? source[3] : 0xFF; }
                    else { pixel[0] = pixel[1] = pixel[2] = source[0]; pixel[3] = format == 2 ? source[1] : 0xFF; }
                } else {
                    if (format >= 3) { pixel[0] = source[1]; pixel[1] = format == 4 ? source[3] : 0xFF; }
                    else { pixel[0] = source[0]; pixel[1] = format == 2 ? source[1] : 0xFF; }
                }
            }
        } else if (type == 4 && palette != NULL && (paletteType == 3 || paletteType == 4) && pixelSize == 4) {
            // type 3: an alpha plane, then an index plane into colours; type 4: indices into colours with their alpha
            const size_t planes = paletteType == 3 ? 2 : 1;
            rows = (uint32_t) (length / ((size_t) width * planes));
            if (rows > height - row) rows = height - row;
            const size_t n = (size_t) width * rows;
            const uint8_t *indices = paletteType == 3 ? dec + (length / 2 / width) * width : dec;
            if (paletteType == 3) indices = dec + (length / (2 * (size_t) width)) * (size_t) width;
            for (size_t i = 0; i < n && ok; i++) {
                const uint32_t index = indices[i];
                if (index >= paletteSize) { ok = NO; break; }
                const uint32_t entry = le32(palette + (size_t) index * 4);
                uint8_t *pixel = target + i * 4;
                pixel[0] = (uint8_t) entry; pixel[1] = (uint8_t) (entry >> 8); pixel[2] = (uint8_t) (entry >> 16);
                pixel[3] = paletteType == 3 ? dec[i] : (uint8_t) (entry >> 24);
            }
        } else {
            ok = NO;
        }
        if (rows == 0) ok = NO;
        row += rows;
    }
    free(scratch);
    return ok && row == height ? result : nil;
}


// The pixels of a bitmap rendition, rows top first, and their stride; nil if
// the rendition is not a bitmap this reader understands.
static NSData *decodeBitmapPixels(Span rendition, size_t *strideOut) {
    uint32_t width = le32(rendition.bytes + 12), height = le32(rendition.bytes + 16);
    size_t pixelSize = bytesPerPixel(le32(rendition.bytes + 24));
    Span data;
    if (pixelSize == 0 || width == 0 || height == 0 || width > MaxImageSide || height > MaxImageSide ||
        !renditionData(rendition, &data) || data.length < 16 || memcmp(data.bytes, "MLEC", 4) != 0)
        return nil;
    uint32_t compression = le32(data.bytes + 8), lengthOrCount = le32(data.bytes + 12);
    Span body;
    spanFrom(data, 16, &body);
    // Generous room for row padding: a stride rounded up to 64 bytes.
    size_t bound = ((size_t) width * pixelSize + 63) / 64 * 64 * height;

    NSMutableData *pixels = nil;
    if (compression == CompressionRunLength) {
        pixels = decodeRunLength(body, pixelSize, width, height);
    } else if (compression == CompressionLZFSE || compression == CompressionNone) {
        pixels = [NSMutableData data];
        if (body.length >= 4 && memcmp(body.bytes, "KCBC", 4) == 0) {
            // One block after the other for as long as there are blocks: the number in the header is their
            // count in some files and not in others (the packed artwork of an appearance catalog).
            size_t position = 0;
            for (;;) {
                Span chunk;
                if (!spanWithin(body, position, 20, &chunk) || memcmp(chunk.bytes, "KCBC", 4) != 0) {
                    if (position == 0)
                        return nil;
                    break;
                }
                uint32_t length = le32(chunk.bytes + 16);
                if (!spanWithin(body, position + 20, length, &chunk))
                    return nil;
                if (compression == CompressionNone)
                    [pixels appendBytes: chunk.bytes length: chunk.length];
                else if (!appendLZFSE(pixels, chunk, bound - [pixels length]))
                    return nil;
                position += 20 + length;
            }
        } else {
            Span stream;
            if (!spanWithin(body, 0, MIN((size_t) lengthOrCount, body.length), &stream))
                return nil;
            if (compression == CompressionNone)
                [pixels appendBytes: stream.bytes length: stream.length];
            else if (!appendLZFSE(pixels, stream, bound))
                return nil;
        }
    } else if (compression == CompressionDeepmap2) {
        if (body.length >= 4 && memcmp(body.bytes, "KCBC", 4) == 0) {
            // R562: a large picture comes in blocks of rows (their number is in the block's header), each a deepmap2 stream of its own.
            pixels = [NSMutableData data];
            size_t position = 0;
            for (uint32_t row = 0; row < height;) {
                Span chunk;
                if (!spanWithin(body, position, 20, &chunk) || memcmp(chunk.bytes, "KCBC", 4) != 0)
                    return nil;
                uint32_t rows = le32(chunk.bytes + 12), length = le32(chunk.bytes + 16);
                if (rows == 0 || rows > height - row || !spanWithin(body, position + 20, length, &chunk))
                    return nil;
                NSData *block = decodeDeepmap2(chunk, pixelSize, width, rows);
                if (block == nil)
                    return nil;
                [pixels appendData: block];
                position += 20 + length;
                row += rows;
            }
        } else
            pixels = decodeDeepmap2(body, pixelSize, width, height);
    }
    if (pixels == nil || [pixels length] % height != 0 || [pixels length] / height < (size_t) width * pixelSize)
        return nil;
    *strideOut = [pixels length] / height;
    return pixels;
}

// An NSBitmapImageRep of the given region of the pixels, converted to RGBA.
static NSBitmapImageRep *bitmapFromPixels(NSData *pixels, size_t stride, uint32_t pixelFormat, uint32_t x, uint32_t y,
                                          uint32_t width, uint32_t height, CGFloat scale) {
    size_t pixelSize = bytesPerPixel(pixelFormat);
    if (pixelSize == 0 || width == 0 || height == 0 || x + (size_t) width > stride / pixelSize ||
        (size_t) (y + height) * stride > [pixels length])
        return nil;
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL
                                                                     pixelsWide: width
                                                                     pixelsHigh: height
                                                                  bitsPerSample: 8
                                                                samplesPerPixel: 4
                                                                       hasAlpha: YES
                                                                       isPlanar: NO
                                                                 colorSpaceName: NSDeviceRGBColorSpace
                                                                    bytesPerRow: width * 4
                                                                   bitsPerPixel: 32] autorelease];
    uint8_t *out = [rep bitmapData];
    const uint8_t *in = [pixels bytes];
    for (uint32_t row = 0; row < height; row++) {
        const uint8_t *source = in + (size_t) (y + row) * stride + (size_t) x * pixelSize;
        uint8_t *target = out + (size_t) row * width * 4;
        for (uint32_t column = 0; column < width; column++, source += pixelSize, target += 4) {
            if (pixelFormat == PixelFormatARGB) {
                target[0] = source[2];
                target[1] = source[1];
                target[2] = source[0];
                target[3] = source[3];
            } else {
                target[0] = target[1] = target[2] = source[0];
                target[3] = source[1];
            }
        }
    }
    [rep setSize: NSMakeSize(width / scale, height / scale)];
    return rep;
}

// What the leaves of the trees fill in while the catalog's images are indexed.
struct ImageIndex {
    NSMutableDictionary *identifiers;
    NSMutableDictionary *renditions;
    const KeyFormat *format;
};

static void imageFacetLeaf(Span key, Span value, void *context) {
    struct ImageIndex *p = context;
    if (value.length < 6)
        return;
    size_t count = le16(value.bytes + 4);
    if (count > (value.length - 6) / 4)
        return;
    for (size_t i = 0; i < count; i++) {
        const uint8_t *pair = value.bytes + 6 + 4 * i;
        if (le16(pair) != AttributeIdentifier)
            continue;
        NSString *name = [[[NSString alloc] initWithBytes: key.bytes length: key.length encoding: NSUTF8StringEncoding] autorelease];
        if (name != nil)
            [p->identifiers setObject: [NSNumber numberWithUnsignedShort: le16(pair + 2)] forKey: name];
    }
}

static void imageRenditionLeaf(Span key, Span value, void *context) {
    struct ImageIndex *p = context;
    if (value.length < RenditionHeaderSize || memcmp(value.bytes, "ISTC", 4) != 0)
        return;
    NSAssetCatalogRendition *rendition = [[[NSAssetCatalogRendition alloc] init] autorelease];
    rendition->key = key;
    rendition->value = value;
    NSNumber *identifier = [NSNumber numberWithUnsignedShort: keyAttribute(p->format, key, AttributeIdentifier)];
    uint16_t layout = le16(value.bytes + 36);
    if (layout == RenditionLayoutPackedImage)
        identifier = [NSNumber numberWithInt: -1];
    NSMutableArray *list = [p->renditions objectForKey: identifier];
    if (list == nil) {
        list = [NSMutableArray array];
        [p->renditions setObject: list forKey: identifier];
    }
    [list addObject: rendition];
}

// LogicBridge: images have appearance variants like colours. The identifiers of the catalog's dark appearances (the
// plain ones; the high-contrast variants are not chosen), and whether the application currently draws dark.
static void darkImageAppearanceLeaf(Span key, Span value, void *context) {
    if (value.length >= 2 && key.length >= 4 && memmem(key.bytes, key.length, "Dark", 4) != NULL &&
        memmem(key.bytes, key.length, "Accessibility", 13) == NULL && memmem(key.bytes, key.length, "HighContrast", 12) == NULL)
        [(NSMutableSet *) context addObject: [NSNumber numberWithUnsignedShort: le16(value.bytes)]];
}

static BOOL applicationDrawsDark(void) {
    NSAppearance *appearance = [NSAppearance currentDrawingAppearance];
    if (appearance == nil)
        appearance = [NSApp effectiveAppearance];
    NSAppearanceName match = [appearance bestMatchFromAppearancesWithNames:
        [NSArray arrayWithObjects: NSAppearanceNameAqua, NSAppearanceNameDarkAqua, nil]];
    return match != nil && [match isEqualToString: NSAppearanceNameDarkAqua];
}

// Lower is better: the appearance that is drawn, then the default appearance, then any other; within one appearance the
// standard gamut.
static unsigned imageRank(const KeyFormat *format, Span key, NSSet *darkAppearances, BOOL wantDark) {
    unsigned appearance = keyAttribute(format, key, AttributeAppearance);
    BOOL dark = appearance != 0 && [darkAppearances containsObject: [NSNumber numberWithUnsignedShort: appearance]];
    unsigned order = appearance == 0 ? (wantDark ? 1 : 0) : dark == wantDark ? (wantDark ? 0 : 1) : 2;
    return (order * 64 + (appearance & 31)) * 2 + (keyAttribute(format, key, AttributeDisplayGamut) != 0);
}

@implementation NSAssetCatalog

- (void) _indexImages {
    if (_renditions != nil)
        return;
    NSMutableDictionary *identifiers = [NSMutableDictionary dictionary];
    NSMutableDictionary *renditions = [NSMutableDictionary dictionary];
    BOMStore bom;
    KeyFormat format;
    if (_data != nil && bomOpen((Span) { [_data bytes], [_data length] }, &bom) && readKeyFormat(&bom, &format)) {
        struct ImageIndex index = {identifiers, renditions, &format};
        bomTree(&bom, "FACETKEYS", imageFacetLeaf, &index);
        bomTree(&bom, "RENDITIONS", imageRenditionLeaf, &index);
    }
    _identifiers = [identifiers copy];
    _renditions = [renditions copy];
    _packedImages = [[NSMutableDictionary alloc] init];
}

- (BOOL) _keyFormat: (KeyFormat *) format {
    BOMStore bom;
    return _data != nil && bomOpen((Span) { [_data bytes], [_data length] }, &bom) && readKeyFormat(&bom, format);
}

// The bitmap of an internal link: the frame of the packed rendition whose key
// has the attribute values the link lists.
- (NSBitmapImageRep *) _linkedBitmap: (Span) rendition format: (const KeyFormat *) format scale: (CGFloat) scale {
    Span link;
    if (!renditionTLV(rendition, TLVInternalLink, &link) || link.length < 30 || memcmp(link.bytes, "KLNI", 4) != 0)
        { if (getenv("LB_TRACE_THEME_READ")) fprintf(stderr, "LB_THEME_READ   link fails at step 1\n"); return nil; }
    uint32_t x = le32(link.bytes + 8), y = le32(link.bytes + 12), width = le32(link.bytes + 16), height = le32(link.bytes + 20);
    uint32_t keyLength = le32(link.bytes + 26);
    Span pairs;
    if (!spanWithin(link, 30, keyLength, &pairs))
        { if (getenv("LB_TRACE_THEME_READ")) fprintf(stderr, "LB_THEME_READ   link fails at step 2\n"); return nil; }

    // The packed image is found by the key the link lists. Its pixel format is its own: in an appearance catalog
    // most links say ARGB while the artwork they point into is gray with alpha.
    NSAssetCatalogRendition *packed = nil;
    for (NSAssetCatalogRendition *candidate in [_renditions objectForKey: [NSNumber numberWithInt: -1]]) {
        BOOL matches = YES;
        size_t pairCount = 0;
        for (size_t i = 0; i + 4 <= pairs.length && matches; i += 4) {
            uint16_t attribute = le16(pairs.bytes + i), value = le16(pairs.bytes + i + 2);
            if (attribute != 0) {
                pairCount++;
                if (keyAttribute(format, candidate->key, attribute) != value)
                    matches = NO;
            }
        }
        if (!matches)
            continue;
        size_t nonZero = 0;
        for (size_t i = 0; i + 2 <= candidate->key.length; i += 2)
            if (le16(candidate->key.bytes + i) != 0)
                nonZero++;
        if (nonZero == pairCount) {
            packed = candidate;
            break;
        }
        if (packed == nil)
            packed = candidate;
    }
    if (packed == nil)
        { if (getenv("LB_TRACE_THEME_READ")) fprintf(stderr, "LB_THEME_READ   link fails at step 3\n"); return nil; }

    NSValue *cacheKey = [NSValue valueWithPointer: packed->value.bytes];
    NSArray *decoded = [_packedImages objectForKey: cacheKey];
    if (decoded == nil) {
        size_t stride = 0;
        NSData *pixels = decodeBitmapPixels(packed->value, &stride);
        if (pixels == nil)
            { if (getenv("LB_TRACE_THEME_READ")) fprintf(stderr, "LB_THEME_READ   link fails at step 4\n"); return nil; }
        decoded = [NSArray arrayWithObjects: pixels, [NSNumber numberWithUnsignedLong: stride], nil];
        [_packedImages setObject: decoded forKey: cacheKey];
    }
    uint32_t packedHeight = le32(packed->value.bytes + 16);
    if (y > packedHeight || height > packedHeight - y)
        { if (getenv("LB_TRACE_THEME_READ")) fprintf(stderr, "LB_THEME_READ   link fails at step 5\n"); return nil; }
    uint32_t topY = packedHeight - y - height;
    return bitmapFromPixels([decoded objectAtIndex: 0], [[decoded objectAtIndex: 1] unsignedLongValue],
                            le32(packed->value.bytes + 24), x, topY, width, height, scale);
}

// LogicBridge: the picture of an SVG rendition is made again for a destination that has more pixels than it, as macOS does with
// artwork whose vector data is preserved. The document stays with the bitmap, and so do its last few sizes.
static const char svgDocumentKey, svgPicturesKey, svgBlackKey; // (black: a symbol, of which only the coverage counts)
static void LBMakeBlack(NSBitmapImageRep *rep);

static NSBitmapImageRep *largerPicture(NSBitmapImageRep *rep, CGContextRef context) {
    NSData *svg = context != NULL ? objc_getAssociatedObject(rep, &svgDocumentKey) : nil;
    NSSize size = [rep size];

    if (svg == nil || !(size.width > 0 && size.height > 0))
        return nil;
    CGAffineTransform m = CGContextGetUserSpaceToDeviceSpaceTransform(context);
    CGFloat scale = MAX(hypot(m.a, m.b), hypot(m.c, m.d));

    if (!isfinite(scale) || size.width * scale <= [rep pixelsWide] + 0.5)
        return nil;
    scale = MIN(scale, 2048 / MAX(size.width, size.height));

    NSInteger wide = lround(size.width * scale);

    @synchronized(rep) {
        NSMutableArray *kept = objc_getAssociatedObject(rep, &svgPicturesKey);

        for (NSBitmapImageRep *picture in kept)
            if (labs([picture pixelsWide] - wide) <= 1)
                return [[picture retain] autorelease];
        NSBitmapImageRep *picture = NSRenderSVGData(svg, size, scale);
        if (picture == nil || [picture pixelsWide] <= [rep pixelsWide])
            return nil;
        if (objc_getAssociatedObject(rep, &svgBlackKey) != nil)
            LBMakeBlack(picture);
        if (kept == nil) {
            kept = [NSMutableArray array];
            objc_setAssociatedObject(rep, &svgPicturesKey, kept, OBJC_ASSOCIATION_RETAIN);
        }
        // (Small ones of many sizes: Logic's track headers draw their icon in another size at every step of the divider above the editor.)
        NSUInteger most = MAX((NSUInteger) 4, MIN((NSUInteger) 64, (NSUInteger) (1024 * 1024 / MAX((NSInteger) 1, wide * wide * 4))));
        while ([kept count] >= most)
            [kept removeObjectAtIndex: 0];
        [kept addObject: picture];
        return picture;
    }
}

static BOOL (*plainDraw)(id, SEL);
static BOOL drawVector(NSBitmapImageRep *self, SEL cmd) {
    NSBitmapImageRep *larger = largerPicture(self, NSCurrentGraphicsPort());

    if (larger == nil)
        return plainDraw(self, cmd);
    NSSize size = [self size];
    [larger setSize: size];
    return plainDraw(larger, cmd);
}

static void keepDocument(NSBitmapImageRep *rep, NSData *svg, BOOL black) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method draw = class_getInstanceMethod([NSBitmapImageRep class], @selector(draw));
        plainDraw = (BOOL (*)(id, SEL)) method_setImplementation(draw, (IMP) drawVector);
    });
    if (black)
        objc_setAssociatedObject(rep, &svgBlackKey, svg, OBJC_ASSOCIATION_RETAIN);
    objc_setAssociatedObject(rep, &svgDocumentKey, svg, OBJC_ASSOCIATION_RETAIN);
}

- (NSImageRep *) _representation: (NSAssetCatalogRendition *) rendition format: (const KeyFormat *) format {
    Span value = rendition->value;
    uint16_t layout = le16(value.bytes + 36);
    uint32_t pixelFormat = le32(value.bytes + 24);
    CGFloat scale = le32(value.bytes + 20) / 100.0;
    if (scale <= 0)
        scale = 1;

    if (pixelFormat == PixelFormatPDF || pixelFormat == PixelFormatSVG || pixelFormat == PixelFormatJPEG) {
        Span data;
        if (!renditionData(value, &data) || data.length < 12 || memcmp(data.bytes, "DWAR", 4) != 0)
            return nil;
        Span payload;
        if (!spanWithin(data, 12, le32(data.bytes + 8), &payload))
            return nil;
        if (pixelFormat == PixelFormatPDF)
            return [NSPDFImageRep imageRepWithData: [NSData dataWithBytes: payload.bytes length: payload.length]];
        if (pixelFormat == PixelFormatJPEG) {
            // The payload is the JPEG file as it was given to actool, with the same wrapper as a PDF.
            NSBitmapImageRep *jpeg = [NSBitmapImageRep imageRepWithData: [NSData dataWithBytes: payload.bytes
                                                                                         length: payload.length]];
            if (jpeg != nil && scale > 1)
                [jpeg setSize: NSMakeSize([jpeg pixelsWide] / scale, [jpeg pixelsHigh] / scale)];
            return jpeg;
        }

        NSData *svgData = svgDocument(payload);
        NSSize pointSize = NSMakeSize(le32(value.bytes + 12) / scale, le32(value.bytes + 16) / scale);
        NSBitmapImageRep *picture = NSRenderSVGData(svgData, pointSize, scale);
        if (picture != nil && svgData != nil)
            keepDocument(picture, svgData, NO);
        return picture;
    }
    if (layout == RenditionLayoutInternalLink)
        return [self _linkedBitmap: value format: format scale: scale];
    size_t stride = 0;
    NSData *pixels = decodeBitmapPixels(value, &stride);
    if (pixels == nil)
        return nil;
    return bitmapFromPixels(pixels, stride, pixelFormat, 0, 0, le32(value.bytes + 12), le32(value.bytes + 16), scale);
}

// A custom symbol is an image set of vector glyph renditions: one SVG per glyph weight (1 ultralight to 9
// black) and glyph size (1 small, 2 medium, 3 large). Each SVG is normalized to a nominal point size of 13: its
// viewBox is the size in points of the symbol's content at 13 points, which is how a symbol's own metrics are
// stored in the catalog.
// Observed on macOS 26.7.3 with catalogs that actool compiled from custom symbol sets (black-box, through
// +imageNamed: and -imageWithSymbolConfiguration:): the image of such a set is a template whose size depends on
// the configuration, 13 points, the regular weight and the medium scale when there is none.
//  - The content is the viewBox of the weight and scale's rendition, scaled by the point size over 13.
//  - Each side of the image adds one point of padding for every 14.6 points of point size, rounded to the
//    nearest whole number, so the padding is 2 at 13 points and 4 at 22; the content is centred. The content
//    size is rounded up to whole points before the padding is added. (Fit to 612 measurements of integral
//    point sizes from 4 to 96; three of them are one point larger on macOS than this gives.)
//  - The weight is the glyph weight nearest to the requested one (compared as doubles, an exact tie going to the
//    heavier); the scale picks
//    the glyph size, small, medium or large, and a symbol without that size uses the nearest one it has.
//  - A custom symbol is a template whatever the set's rendering intent.
// Not modelled: a symbol that has margin guides gets no horizontal padding on macOS, which is not visible in
// the catalog's renditions, and the alignment rect.
// Test: tests/appkit-nsimage-symbol-name-catalog-actool.m
static BOOL svgViewBoxSize(NSData *svg, NSSize *size) {
    const char *at = memmem([svg bytes], [svg length], "viewBox=\"", 9);
    if (at == NULL)
        return NO;
    at += 9;
    size_t room = [svg length] - (size_t) (at - (const char *) [svg bytes]);
    char text[96];
    size_t length = room < sizeof(text) - 1 ? room : sizeof(text) - 1;
    memcpy(text, at, length);
    text[length] = 0;
    double x, y, w, h;
    if (sscanf(text, "%lf %lf %lf %lf", &x, &y, &w, &h) != 4 || !isfinite(w) || !isfinite(h) || w <= 0 || h <= 0)
        return NO;
    *size = NSMakeSize(w, h);
    return YES;
}

// The mean coverage (alpha, 0 to 1) of a bitmap; 1 when it has none to read.
static double LBBitmapInk(NSBitmapImageRep *rep) {
    const unsigned char *bytes = [rep respondsToSelector: @selector(bitmapData)] ? [rep bitmapData] : NULL;
    NSInteger width = [rep pixelsWide], height = [rep pixelsHigh], step = bytes != NULL ? [rep bitsPerPixel] / 8 : 0;
    if (bytes == NULL || step < 1 || width < 1 || height < 1 || ![rep hasAlpha])
        return 1;
    int alpha = ([rep bitmapFormat] & NSAlphaFirstBitmapFormat) != 0 ? 0 : (int) step - 1;
    double sum = 0;
    for (NSInteger y = 0; y < height; y++)
        for (NSInteger x = 0; x < width; x++)
            sum += bytes[y * [rep bytesPerRow] + x * step + alpha];
    return sum / 255 / width / height;
}

// The largest alpha of a bitmap (0 to 255).
static int LBBitmapPeak(NSBitmapImageRep *rep) {
    const unsigned char *bytes = [rep bitmapData];
    NSInteger step = [rep bitsPerPixel] / 8;
    int alpha = ([rep bitmapFormat] & NSAlphaFirstBitmapFormat) != 0 ? 0 : (int) step - 1, peak = 0;
    for (NSInteger y = 0; bytes != NULL && step > 0 && y < [rep pixelsHigh]; y++)
        for (NSInteger x = 0; x < [rep pixelsWide]; x++)
            peak = MAX(peak, bytes[y * [rep bytesPerRow] + x * step + alpha]);
    return peak;
}

// A symbol's picture is a template: only its coverage counts. The document's own colours (its preview or multicolour
// ones) must not be taken for a coloured picture by what draws it, so the picture is black.
static void LBMakeBlack(NSBitmapImageRep *rep) {
    unsigned char *bytes = [rep bitmapData];
    NSInteger step = [rep bitsPerPixel] / 8;
    if (bytes == NULL || step < 2 || [rep bitsPerSample] != 8 || ![rep hasAlpha])
        return;
    int alpha = ([rep bitmapFormat] & NSAlphaFirstBitmapFormat) != 0 ? 0 : (int) step - 1;
    for (NSInteger y = 0; y < [rep pixelsHigh]; y++)
        for (NSInteger x = 0; x < [rep pixelsWide]; x++)
            for (int i = 0; i < step; i++)
                if (i != alpha)
                    bytes[y * [rep bytesPerRow] + x * step + i] = 0;
}

// LB_TRACE_SYMBOLS=1: how each catalog symbol was drawn.
static void LBTraceSymbol(NSString *name, NSData *svg, NSBitmapImageRep *content, double ink, double expected, int weight, int size, int wanted,
                          NSSize nominal) {
    fprintf(stderr, "LB_SYMBOLS %s weight %d size %d wanted %d nominal %.1fx%.1f ink %.3f bitmap ink %.3f bytes %lu peak %d\n", [name UTF8String], weight,
            size, wanted, nominal.width, nominal.height, ink, expected, (unsigned long) [svg length], LBBitmapPeak(content));
}

- (NSImage *) symbolImageNamed: (NSString *) name pointSize: (CGFloat) pointSize weight: (CGFloat) weight
                         scale: (NSInteger) symbolScale {
    static const double weights[9] = { -0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62 };
    KeyFormat format;
    if (name == nil || ![self _keyFormat: &format] || format.slots[AttributeGlyphWeight] < 0 ||
        format.slots[AttributeGlyphSize] < 0)
        return nil;

    NSAssetCatalogRendition *glyphs[10][4] = { { nil } };
    NSAssetCatalogRendition *drawn[4] = { nil }; // the catalog's own bitmaps of the regular weight, by glyph size
    unsigned ranks[10][4];
    @synchronized(self) {
        [self _indexImages];
        NSNumber *identifier = [_identifiers objectForKey: name];
        for (NSAssetCatalogRendition *rendition in identifier ? [_renditions objectForKey: identifier] : nil) {
            unsigned glyphWeight = keyAttribute(&format, rendition->key, AttributeGlyphWeight);
            unsigned glyphSize = keyAttribute(&format, rendition->key, AttributeGlyphSize);
            if (bytesPerPixel(le32(rendition->value.bytes + 24)) != 0 && glyphWeight == 4 && glyphSize >= 1 && glyphSize <= 3 &&
                keyAttribute(&format, rendition->key, 9) == 0 &&
                (drawn[glyphSize] == nil || le32(rendition->value.bytes + 20) > le32(drawn[glyphSize]->value.bytes + 20)))
                drawn[glyphSize] = rendition;
            if (le32(rendition->value.bytes + 24) != PixelFormatSVG || glyphWeight < 1 || glyphWeight > 9 ||
                glyphSize < 1 || glyphSize > 3)
                continue;
            unsigned rank = keyAttribute(&format, rendition->key, AttributeAppearance) * 2 +
                            (keyAttribute(&format, rendition->key, AttributeDisplayGamut) != 0);
            if (glyphs[glyphWeight][glyphSize] == nil || rank < ranks[glyphWeight][glyphSize]) {
                glyphs[glyphWeight][glyphSize] = rendition;
                ranks[glyphWeight][glyphSize] = rank;
            }
        }
    }

    int chosenWeight = 0;
    volatile double nearest = 0;
    for (int w = 1; w <= 9; w++) {
        if (glyphs[w][1] == nil && glyphs[w][2] == nil && glyphs[w][3] == nil)
            continue;
        // Stored to a double so that the comparison does not depend on the extended precision of the i386 FPU.
        volatile double distance = fabs(weights[w - 1] - (isfinite(weight) ? (double) weight : 0));
        if (chosenWeight == 0 || distance <= nearest) {
            chosenWeight = w;
            nearest = distance;
        }
    }
    if (chosenWeight == 0)
        return nil;
    int wanted = symbolScale >= 1 && symbolScale <= 3 ? (int) symbolScale : 2;
    int chosenSize = 0;
    for (int distance = 0; distance <= 2 && chosenSize == 0; distance++) {
        if (wanted - distance >= 1 && glyphs[chosenWeight][wanted - distance] != nil)
            chosenSize = wanted - distance;
        else if (wanted + distance <= 3 && glyphs[chosenWeight][wanted + distance] != nil)
            chosenSize = wanted + distance;
    }

    Span data, payload;
    Span value = glyphs[chosenWeight][chosenSize]->value;
    NSSize nominal;
    if (!renditionData(value, &data) || data.length < 12 || memcmp(data.bytes, "DWAR", 4) != 0 ||
        !spanWithin(data, 12, le32(data.bytes + 8), &payload))
        return nil;
    NSData *svg = svgDocument(payload);
    if (svg == nil || !svgViewBoxSize(svg, &nominal))
        return nil;

    // LogicBridge: a set drawn for one glyph size only (small, as the templates' "-S" variants) is scaled for the others.
    // The catalog's bitmap of the wanted size at 13 points says by how much; its larger side is exact to half a pixel.
    NSAssetCatalogRendition *reference = drawn[wanted];
    if (reference != nil && chosenSize != wanted) {
        double pixels = le32(reference->value.bytes + 20) / 100.0;
        double side = MAX(le32(reference->value.bytes + 12), le32(reference->value.bytes + 16)) / (pixels > 0 ? pixels : 1);
        double factor = side / MAX(nominal.width, nominal.height);
        if (factor > 0.5 && factor < 2.5)
            nominal = NSMakeSize(nominal.width * factor, nominal.height * factor);
    }

    CGFloat points = isfinite(pointSize) && pointSize > 0 ? pointSize : 13;
    CGFloat contentWidth = nominal.width * points / 13, contentHeight = nominal.height * points / 13;
    CGFloat padding = 2 * floor(points / 14.61 + 0.5);
    NSSize size = NSMakeSize(ceil(contentWidth - 1e-6) + padding, ceil(contentHeight - 1e-6) + padding);
    if (size.width > MaxImageSide || size.height > MaxImageSide)
        return nil;
    // LogicBridge: the drawn picture is kept. A program asks for the same symbols again and again (Logic for those of every button of
    // its control bar at every step of a drag in the ruler), and reading and drawing the document each time took most of the step.
    static char drawnKey;
    NSString *drawing = [NSString stringWithFormat: @"%@/%d/%d/%d/%.17g", name, chosenWeight, chosenSize, wanted, (double) points];
    NSBitmapImageRep *content = nil;
    @synchronized(self) {
        content = [[[(NSDictionary *) objc_getAssociatedObject(self, &drawnKey) objectForKey: drawing] retain] autorelease];
    }
    if (content == nil) {
    content = NSRenderSVGData(svg, NSMakeSize(contentWidth, contentHeight), 2.0);
    // What the SVG renderer cannot draw (far from the coverage of the catalog's own bitmap of the symbol) is taken from
    // that bitmap.
    NSBitmapImageRep *bitmap = reference != nil ? (NSBitmapImageRep *) [self _representation: reference format: &format] : nil;
    double ink = content != nil ? LBBitmapInk(content) : 0, expected = bitmap != nil ? LBBitmapInk(bitmap) : ink;
    if (getenv("LB_TRACE_SYMBOLS") != NULL)
        LBTraceSymbol(name, svg, content, ink, bitmap != nil ? expected : -1, chosenWeight, chosenSize, wanted, nominal);
    if (bitmap != nil && (ink < 0.6 * expected || ink > 1.7 * expected))
        content = bitmap;
    else if (content != nil) {
        LBMakeBlack(content);
        keepDocument(content, svg, YES);
    }
    if (getenv("LB_TRACE_SYMBOLS") != NULL && content == bitmap && bitmap != nil)
        fprintf(stderr, "LB_SYMBOLS   %s from the bitmap, peak %d, class %s\n", [name UTF8String], LBBitmapPeak(bitmap), object_getClassName(bitmap));
    if (content == nil)
        return nil;
    @synchronized(self) {
        NSMutableDictionary *pictures = objc_getAssociatedObject(self, &drawnKey);
        if (pictures == nil) {
            pictures = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(self, &drawnKey, pictures, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if ([pictures count] > 1000)
            [pictures removeAllObjects];
        [pictures setObject: content forKey: drawing];
    }
    }

    NSRect inside = NSMakeRect((size.width - contentWidth) / 2, (size.height - contentHeight) / 2, contentWidth, contentHeight);
#if __BLOCKS__
    NSCustomImageRep *rep = [[[NSCustomImageRep alloc] initWithSize: size flipped: NO
                                                     drawingHandler: ^BOOL(NSRect rect) {
        [content drawInRect: NSMakeRect(rect.origin.x + inside.origin.x * rect.size.width / size.width,
                                        rect.origin.y + inside.origin.y * rect.size.height / size.height,
                                        inside.size.width * rect.size.width / size.width,
                                        inside.size.height * rect.size.height / size.height)];
        return YES;
    }] autorelease];
#else
    // without Blocks the padded symbol is drawn once, at the scale the content was rendered at
    NSBitmapImageRep *rep = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL
                                                                      pixelsWide: (NSInteger) (size.width * 2)
                                                                      pixelsHigh: (NSInteger) (size.height * 2)
                                                                   bitsPerSample: 8
                                                                 samplesPerPixel: 4
                                                                        hasAlpha: YES
                                                                        isPlanar: NO
                                                                  colorSpaceName: NSCalibratedRGBColorSpace
                                                                     bytesPerRow: 0
                                                                    bitsPerPixel: 0] autorelease];
    [rep setSize: size];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext: [NSGraphicsContext graphicsContextWithBitmapImageRep: rep]];
    [content drawInRect: inside];
    [NSGraphicsContext restoreGraphicsState];
#endif
    NSImage *image = [[[NSImage alloc] initWithSize: size] autorelease];
    [image addRepresentation: rep];
    [image setTemplate: YES];
    [image _setCatalogSymbolSource: self name: name];
    return image;
}

// LogicBridge R540: an image that was made is kept, and the caller gets a copy (its representations are shared). Views that ask by name every
// time they come into a window had the PDF or the bitmap of the image read again each time.
- (NSImage *) imageNamed: (NSString *) name {
    if (name == nil)
        return nil;
    NSString *key = [(applicationDrawsDark() ? @"image dark " : @"image ") stringByAppendingString: name];
    @synchronized(self) {
        id known = [_packedImages objectForKey: key];
        if (known == nil) {
            known = [self _imageMadeNamed: name];
            [_packedImages setObject: known != nil ? known : (id) [NSNull null] forKey: key];
        }
        return known == (id) [NSNull null] ? nil : [[known copy] autorelease];
    }
}

- (NSImage *) _imageMadeNamed: (NSString *) name {
    KeyFormat format;
    if (name == nil || ![self _keyFormat: &format])
        return nil;
    NSImage *symbol = [self symbolImageNamed: name pointSize: 0 weight: 0 scale: 0];
    if (symbol != nil)
        return symbol;
    @synchronized(self) {
        [self _indexImages];
        NSNumber *identifier = [_identifiers objectForKey: name];
        NSArray *renditions = identifier ? [_renditions objectForKey: identifier] : nil;

        // For each variant (the key without the appearance and the display
        // gamut), the rendition of the appearance that is drawn (LogicBridge: dark
        // variants in Dark Mode), else of the default appearance, and the standard
        // gamut if there is one.
        NSMutableSet *darkAppearances = [NSMutableSet set];
        BOMStore bom;
        if (_data != nil && bomOpen((Span) { [_data bytes], [_data length] }, &bom))
            bomTree(&bom, "APPEARANCEKEYS", darkImageAppearanceLeaf, darkAppearances);
        BOOL wantDark = [darkAppearances count] > 0 && applicationDrawsDark();
        NSMutableDictionary *chosen = [NSMutableDictionary dictionary];
        for (NSAssetCatalogRendition *rendition in renditions) {
            uint32_t pixelFormat = le32(rendition->value.bytes + 24);
            uint16_t layout = le16(rendition->value.bytes + 36);
            if (layout == RenditionLayoutColor ||
                (bytesPerPixel(pixelFormat) == 0 && pixelFormat != PixelFormatPDF && pixelFormat != PixelFormatSVG &&
                 pixelFormat != PixelFormatJPEG))
                continue;
            NSMutableData *variant = [NSMutableData dataWithBytes: rendition->key.bytes length: rendition->key.length];
            uint16_t zero = 0;
            for (unsigned attribute = 0; attribute < 32; attribute++) {
                long slot = format.slots[attribute];
                if ((attribute == AttributeAppearance || attribute == AttributeDisplayGamut) && slot >= 0 &&
                    (size_t) slot < [variant length] / 2)
                    [variant replaceBytesInRange: NSMakeRange(2 * slot, 2) withBytes: &zero];
            }
            [variant appendBytes: &pixelFormat length: sizeof(pixelFormat)];
            NSAssetCatalogRendition *previous = [chosen objectForKey: variant];
            unsigned rank = imageRank(&format, rendition->key, darkAppearances, wantDark);
            if (previous == nil || rank < imageRank(&format, previous->key, darkAppearances, wantDark))
                [chosen setObject: rendition forKey: variant];
        }

        NSMutableArray *ordered = [NSMutableArray arrayWithArray: [chosen allValues]];
        [ordered sortUsingFunction: compareRenditionSizes context: NULL];

        NSImage *image = nil;
        BOOL template = NO;
        for (NSAssetCatalogRendition *rendition in ordered) {
            NSImageRep *rep = [self _representation: rendition format: &format];
            if (rep == nil)
                continue;
            if (image == nil)
                image = [[[NSImage alloc] initWithSize: [rep size]] autorelease];
            [image addRepresentation: rep];
            uint32_t pixelFormat = le32(rendition->value.bytes + 24);
            if ((bytesPerPixel(pixelFormat) != 0 || pixelFormat == PixelFormatSVG) &&
                (((le32(rendition->value.bytes + 8) >> 3) & 3) == 1 ||
                 keyAttribute(&format, rendition->key, AttributeGlyphSize) != 0)) // (a symbol is always a template)
                template = YES;
        }
        [image setTemplate: template];
        // Artwork whose vector data is preserved: beside its bitmaps the document they were made from, without a size of its own.
        NSData *document = nil;
        unsigned best = 0;
        for (NSAssetCatalogRendition *rendition in image != nil ? renditions : nil) {
            Span data, payload;
            unsigned rank = imageRank(&format, rendition->key, darkAppearances, wantDark);

            if (le32(rendition->value.bytes + 24) != PixelFormatSVG || le32(rendition->value.bytes + 12) != 0 || (document != nil && rank >= best) ||
                !renditionData(rendition->value, &data) || data.length < 12 || memcmp(data.bytes, "DWAR", 4) != 0 ||
                !spanWithin(data, 12, le32(data.bytes + 8), &payload))
                continue;
            document = svgDocument(payload);
            best = rank;
        }
        if (document != nil)
            for (NSImageRep *rep in [image representations])
                if ([rep isKindOfClass: [NSBitmapImageRep class]])
                    keepDocument((NSBitmapImageRep *) rep, document, template);
        return image;
    }
}

- (NSData *) dataNamed: (NSString *) name typeIdentifier: (NSString **) outTypeIdentifier {
    if (name == nil || [name length] == 0)
        return nil;

    KeyFormat format;
    if (![self _keyFormat: &format])
        return nil;

    @synchronized(self) {
        [self _indexImages];
        NSNumber *identifier = [_identifiers objectForKey: name];
        NSArray *renditions = identifier ? [_renditions objectForKey: identifier] : nil;

        NSAssetCatalogRendition *best = nil;
        unsigned bestRank = UINT_MAX;
        Span bestPayload = { NULL, 0 };

        for (NSAssetCatalogRendition *rendition in renditions) {
            uint32_t pixelFormat = le32(rendition->value.bytes + 24);
            uint16_t layout = le16(rendition->value.bytes + 36);
            if (pixelFormat != PixelFormatDATA && layout != RenditionLayoutData)
                continue;

            Span data;
            if (!renditionData(rendition->value, &data) || data.length < 12 || memcmp(data.bytes, "DWAR", 4) != 0)
                continue;
            if (le32(data.bytes + 4) != 0)
                continue;
            Span payload;
            if (!spanWithin(data, 12, le32(data.bytes + 8), &payload))
                continue;

            unsigned rank = keyAttribute(&format, rendition->key, AttributeAppearance) * 2 +
                            (keyAttribute(&format, rendition->key, AttributeDisplayGamut) != 0);
            if (best == nil || rank < bestRank) {
                best = rendition;
                bestRank = rank;
                bestPayload = payload;
            }
        }

        if (best == nil)
            return nil;

        if (outTypeIdentifier != NULL) {
            NSString *typeIdentifier = nil;
            Span utiSpan;
            // The entry of a catalog compiled by actool: the length of the string (with its NUL) as a little-endian word, a
            // reserved word, then the string.
            if (renditionTLV(best->value, TLVUTI, &utiSpan) && utiSpan.length > 8) {
                size_t declared = le32(utiSpan.bytes), available = utiSpan.length - 8;
                size_t len = strnlen((const char *) utiSpan.bytes + 8, declared < available ? declared : available);
                if (len > 0)
                    typeIdentifier = [[[NSString alloc] initWithBytes: utiSpan.bytes + 8
                                                               length: len
                                                             encoding: NSUTF8StringEncoding] autorelease];
            }
            *outTypeIdentifier = [typeIdentifier length] > 0 ? typeIdentifier : @"public.data";
        }
        return [NSData dataWithBytes: bestPayload.bytes length: bestPayload.length];
    }
}

- initWithData: (NSData *) data {
    _colors = [parseCatalogColors(data) retain];
    _data = [data retain];
    return self;
}

- (void) dealloc {
    [_colors release];
    [_data release];
    [_identifiers release];
    [_renditions release];
    [_packedImages release];
    [super dealloc];
}

// LogicBridge: appearance catalogs (an application's own NSAppearance, e.g. Logic's MALogicAppearance.car). Their
// renditions are not named: a control is drawn from the rendition whose key has the control's element and part
// (CoreUI's numbering) and its size, state, value and so on. Every theme rendition of such a file is a link into a
// packed atlas; -_linkedBitmap:format:scale: cuts it out.
+ (NSAssetCatalog *) _catalogAtPath: (NSString *) path {
    static NSMutableDictionary *catalogs = nil;
    if (path == nil)
        return nil;
    @synchronized([NSAssetCatalog class]) {
        if (catalogs == nil)
            catalogs = [[NSMutableDictionary alloc] init];
        NSAssetCatalog *catalog = [catalogs objectForKey: path];
        if (catalog == nil) {
            NSData *data = [NSData dataWithContentsOfFile: path options: NSDataReadingMappedIfSafe error: NULL];
            catalog = [[[self alloc] initWithData: data ? data : [NSData data]] autorelease];
            [catalogs setObject: catalog forKey: path];
        }
        return catalog;
    }
}

// The theme rendition with exactly these key values (layer 0), or nil. The dictionary holds "rep" (the bitmap, its
// size in points), "layout" (CoreUI's layout number of the artwork: 10-12 one part, 20-25 three parts, 30-34 nine
// parts), "slices" (NSValue rects in pixels of the bitmap, origin at its bottom left) and, when the file gives them,
// "inset" (NSValue rect: left, bottom, right and top margin in pixels around the control's body).
- (NSDictionary *) _themeRenditionWithElement: (unsigned) element part: (unsigned) part size: (unsigned) size
                                    direction: (unsigned) direction value: (unsigned) value dimension1: (unsigned) dimension1
                                        state: (unsigned) state presentationState: (unsigned) presentationState
                                        scale: (unsigned) scale {
    [self _indexImages];
    KeyFormat format;
    if (![self _keyFormat: &format])
        return nil;
    NSString *cacheKey = [NSString stringWithFormat: @"theme %u %u %u %u %u %u %u %u %u", element, part, size, direction, value,
                                                     dimension1, state, presentationState, scale];
    id cached = [_packedImages objectForKey: cacheKey];
    if (cached != nil)
        return [cached isKindOfClass: [NSDictionary class]] ? cached : nil;
    NSDictionary *result = nil;
    static int debug = -1;
    if (debug < 0)
        debug = getenv("LB_TRACE_THEME_READ") != NULL;
    if (debug) {
        fprintf(stderr, "LB_THEME_READ groups=%lu group0=%lu packed=%lu\n", (unsigned long) [_renditions count],
                (unsigned long) [[_renditions objectForKey: [NSNumber numberWithUnsignedShort: 0]] count],
                (unsigned long) [[_renditions objectForKey: [NSNumber numberWithInt: -1]] count]);
        int shown = 0;
        for (NSNumber *group in _renditions) {
            NSAssetCatalogRendition *first = [[_renditions objectForKey: group] objectAtIndex: 0];
            if (shown++ < 4)
                fprintf(stderr, "LB_THEME_READ   group %d: %lu renditions, first key element=%u part=%u layout=%u identifier=%u\n", [group intValue],
                        (unsigned long) [[_renditions objectForKey: group] count], keyAttribute(&format, first->key, 1),
                        keyAttribute(&format, first->key, 2), le16(first->value.bytes + 36), keyAttribute(&format, first->key, AttributeIdentifier));
        }
    }
    for (NSAssetCatalogRendition *candidate in [_renditions objectForKey: [NSNumber numberWithUnsignedShort: 0]]) {
        Span key = candidate->key, value_ = candidate->value;
        if (le16(value_.bytes + 36) != RenditionLayoutInternalLink)
            continue;
        if (keyAttribute(&format, key, 1) != element || keyAttribute(&format, key, 2) != part ||
            keyAttribute(&format, key, 3) != size || keyAttribute(&format, key, 4) != direction ||
            keyAttribute(&format, key, 6) != value || keyAttribute(&format, key, 8) != dimension1 ||
            keyAttribute(&format, key, 10) != state || keyAttribute(&format, key, 14) != presentationState ||
            keyAttribute(&format, key, 11) != 0 || keyAttribute(&format, key, AttributeScale) != scale)
            continue;
        NSBitmapImageRep *rep = [self _linkedBitmap: value_ format: &format scale: scale > 0 ? scale : 1];
        if (rep == nil)
            continue;
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject: rep forKey: @"rep"];
        Span link, slices, metrics;
        if (renditionTLV(value_, TLVInternalLink, &link) && link.length >= 26)
            [info setObject: [NSNumber numberWithUnsignedShort: le16(link.bytes + 24)] forKey: @"layout"];
        if (renditionTLV(value_, 1001, &slices) && slices.length >= 4) {
            uint32_t count = le32(slices.bytes);
            NSMutableArray *rects = [NSMutableArray array];
            for (uint32_t i = 0; i < count && 4 + (size_t) (i + 1) * 16 <= slices.length; i++) {
                const uint8_t *q = slices.bytes + 4 + i * 16;
                // In points, like the size of the bitmap: the catalog has them in the artwork's pixels.
                CGFloat k = scale > 0 ? scale : 1;
                [rects addObject: [NSValue valueWithRect: NSMakeRect(le32(q) / k, le32(q + 4) / k, le32(q + 8) / k, le32(q + 12) / k)]];
            }
            [info setObject: rects forKey: @"slices"];
        }
        if (renditionTLV(value_, 1003, &metrics) && metrics.length >= 28 && le32(metrics.bytes) >= 1) {
            const uint8_t *q = metrics.bytes + 4;
            // left/bottom margin, right/top margin, then the size of the body
            CGFloat k = scale > 0 ? scale : 1;
            [info setObject: [NSValue valueWithRect: NSMakeRect(le32(q) / k, le32(q + 4) / k, le32(q + 8) / k, le32(q + 12) / k)] forKey: @"inset"];
        }
        result = info;
        break;
    }
    [_packedImages setObject: result != nil ? (id) result : (id) [NSNull null] forKey: cacheKey];
    return result;
}

+ (NSAssetCatalog *) catalogForBundle: (NSBundle *) bundle {
    static NSMutableDictionary *catalogs = nil;
    static NSMutableDictionary *ofBundle = nil;   // bundle (they are never freed) -> its catalog, or NSNull; asked for with every named colour and image

    if (bundle == nil)
        bundle = [NSBundle mainBundle];
    if (bundle == nil)
        return nil;
    @synchronized([NSAssetCatalog class]) {
        id known = [ofBundle objectForKey: [NSNumber numberWithUnsignedLong: (unsigned long) bundle]];
        if (known != nil)
            return known == [NSNull null] ? nil : known;
    }
    NSString *path = [bundle pathForResource: @"Assets" ofType: @"car"];

    @synchronized([NSAssetCatalog class]) {
        if (ofBundle == nil)
            ofBundle = [[NSMutableDictionary alloc] init];
        if (path == nil) {
            [ofBundle setObject: [NSNull null] forKey: [NSNumber numberWithUnsignedLong: (unsigned long) [bundle retain]]];
            return nil;
        }
        if (catalogs == nil)
            catalogs = [[NSMutableDictionary alloc] init];
        NSAssetCatalog *catalog = [catalogs objectForKey: path];
        if (catalog == nil) {
            NSData *data = [NSData dataWithContentsOfFile: path options: NSDataReadingMappedIfSafe error: NULL];
            catalog = [[[self alloc] initWithData: data ? data : [NSData data]] autorelease];
            [catalogs setObject: catalog forKey: path];
        }
        [ofBundle setObject: catalog forKey: [NSNumber numberWithUnsignedLong: (unsigned long) [bundle retain]]];
        return catalog;
    }
}

- (NSArray *) colorsNamed: (NSString *) name {
    return name == nil ? nil : [_colors objectForKey: name];
}

@end
