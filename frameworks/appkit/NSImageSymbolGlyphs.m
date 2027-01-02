/*
 * Copyright (C) 2026 Lubos Dolezel
 *
 * Darling's own drawings of a few system symbols, glyphs for common symbol names
 * rendered from the Adwaita symbolic icons and supplementary Tabler icons in
 * SystemSymbols (see SystemSymbols/COPYING.Adwaita and
 * SystemSymbols/LICENSE.Tabler), and the generic glyph drawn for every other
 * symbol name. They are not Apple's symbol artwork.
 */
#import <objc/runtime.h>
#import "NSSVGRenderer.h"
#import <AppKit/NSBezierPath.h>
#import <AppKit/NSBitmapImageRep.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSImage.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSString.h>
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>
#import <AppKit/NSGraphicsContext.h>
#include <math.h>
#include <string.h>

typedef void (*GlyphDrawer)(NSRect box, CGFloat line);

// A point at fractions (x, y) of the box, y up.
static NSPoint at(NSRect box, CGFloat x, CGFloat y) {
    return NSMakePoint(NSMinX(box) + x * NSWidth(box), NSMinY(box) + y * NSHeight(box));
}

static NSBezierPath *strokePath(CGFloat line) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setLineWidth: line];
    [path setLineJoinStyle: NSRoundLineJoinStyle];
    [path setLineCapStyle: NSRoundLineCapStyle];
    return path;
}

static void drawPlaceholder(NSRect box, CGFloat line) {
    CGFloat radius = NSWidth(box) / 5.0;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: box xRadius: radius yRadius: radius];
    [path setLineWidth: line];
    [path stroke];
}

// A rounded square with a plus in it.
static void drawPlusSquare(NSRect box, CGFloat line) {
    drawPlaceholder(box, line);
    NSBezierPath *plus = strokePath(line);
    [plus moveToPoint: at(box, 0.5, 0.25)];
    [plus lineToPoint: at(box, 0.5, 0.75)];
    [plus moveToPoint: at(box, 0.25, 0.5)];
    [plus lineToPoint: at(box, 0.75, 0.5)];
    [plus stroke];
}

// A filled triangle pointing up over a filled bar.
static void drawEjectFill(NSRect box, CGFloat line) {
    NSBezierPath *triangle = [NSBezierPath bezierPath];
    [triangle moveToPoint: at(box, 0.5, 0.92)];
    [triangle lineToPoint: at(box, 0.95, 0.4)];
    [triangle lineToPoint: at(box, 0.05, 0.4)];
    [triangle closePath];
    [triangle fill];
    NSRect bar = NSMakeRect(NSMinX(box) + 0.05 * NSWidth(box), NSMinY(box) + 0.08 * NSHeight(box),
                            0.9 * NSWidth(box), 0.16 * NSHeight(box));
    [[NSBezierPath bezierPathWithRoundedRect: bar xRadius: line yRadius: line] fill];
}

// A folder outline: a body with a tab on its top left.
static NSBezierPath *folderPath(NSRect box, CGFloat line) {
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, 0.0, 0.12)];
    [path lineToPoint: at(box, 1.0, 0.12)];
    [path lineToPoint: at(box, 1.0, 0.72)];
    [path lineToPoint: at(box, 0.48, 0.72)];
    [path lineToPoint: at(box, 0.4, 0.86)];
    [path lineToPoint: at(box, 0.0, 0.86)];
    [path closePath];
    return path;
}

static void drawFolder(NSRect box, CGFloat line) {
    NSBezierPath *path = folderPath(box, line);
    [path moveToPoint: at(box, 0.0, 0.62)];
    [path lineToPoint: at(box, 1.0, 0.62)];
    [path stroke];
}

// A globe: a circle with a meridian ellipse, the equator and two parallels.
static void drawNetwork(NSRect box, CGFloat line) {
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    NSRect circle = NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side);
    NSBezierPath *path = strokePath(line);
    [path appendBezierPathWithOvalInRect: circle];
    [path appendBezierPathWithOvalInRect: NSInsetRect(circle, side * 0.25, 0)];
    [path moveToPoint: NSMakePoint(NSMinX(circle), NSMidY(circle))];
    [path lineToPoint: NSMakePoint(NSMaxX(circle), NSMidY(circle))];
    // The parallels at a quarter of the diameter above and below the equator.
    CGFloat offset = side / 4, half = sqrt(side * side / 4 - offset * offset);
    [path moveToPoint: NSMakePoint(NSMidX(circle) - half, NSMidY(circle) + offset)];
    [path lineToPoint: NSMakePoint(NSMidX(circle) + half, NSMidY(circle) + offset)];
    [path moveToPoint: NSMakePoint(NSMidX(circle) - half, NSMidY(circle) - offset)];
    [path lineToPoint: NSMakePoint(NSMidX(circle) + half, NSMidY(circle) - offset)];
    [path stroke];
}

// A compass: a circle with a needle along its diagonal.
static void drawCompass(NSRect box, CGFloat line) {
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    NSRect circle = NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side);
    NSBezierPath *ring = strokePath(line);
    [ring appendBezierPathWithOvalInRect: circle];
    [ring stroke];
    NSBezierPath *needle = [NSBezierPath bezierPath];
    [needle moveToPoint: at(circle, 0.76, 0.76)];
    [needle lineToPoint: at(circle, 0.41, 0.59)];
    [needle lineToPoint: at(circle, 0.24, 0.24)];
    [needle lineToPoint: at(circle, 0.59, 0.41)];
    [needle closePath];
    [needle fill];
}

// A classical building: a pediment over four columns on a base.
static void drawColumns(NSRect box, CGFloat line) {
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, 0.0, 0.72)];
    [path lineToPoint: at(box, 0.5, 0.95)];
    [path lineToPoint: at(box, 1.0, 0.72)];
    [path closePath];
    [path moveToPoint: at(box, 0.08, 0.6)];
    [path lineToPoint: at(box, 0.92, 0.6)];
    for (int column = 0; column < 4; column++) {
        CGFloat x = 0.18 + 0.213 * column;
        [path moveToPoint: at(box, x, 0.52)];
        [path lineToPoint: at(box, x, 0.27)];
    }
    [path moveToPoint: at(box, 0.05, 0.17)];
    [path lineToPoint: at(box, 0.95, 0.17)];
    [path stroke];
}

// A laptop: a screen over a base line.
static void drawLaptop(NSRect box, CGFloat line) {
    NSRect screen = NSMakeRect(NSMinX(box) + 0.1 * NSWidth(box), NSMinY(box) + 0.38 * NSHeight(box),
                               0.8 * NSWidth(box), 0.54 * NSHeight(box));
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect: screen xRadius: NSWidth(box) / 14.0
                                                            yRadius: NSWidth(box) / 14.0];
    [outline setLineWidth: line];
    [outline stroke];
    NSBezierPath *base = strokePath(line);
    [base moveToPoint: at(box, 0.0, 0.28)];
    [base lineToPoint: at(box, 1.0, 0.28)];
    [base stroke];
}

// A laptop with a small headset in front of it: the laptop and a filled visor.
static void drawLaptopHeadset(NSRect box, CGFloat line) {
    drawLaptop(box, line);
    NSRect visor = NSMakeRect(NSMinX(box) + 0.55 * NSWidth(box), NSMinY(box) + 0.04 * NSHeight(box),
                              0.4 * NSWidth(box), 0.18 * NSHeight(box));
    [[NSBezierPath bezierPathWithRoundedRect: visor xRadius: NSHeight(visor) / 2 yRadius: NSHeight(visor) / 2] fill];
}

// The part of box between the fractions (x0, y0) and (x1, y1), y up.
static NSRect part(NSRect box, CGFloat x0, CGFloat y0, CGFloat x1, CGFloat y1) {
    return NSMakeRect(NSMinX(box) + x0 * NSWidth(box), NSMinY(box) + y0 * NSHeight(box),
                      (x1 - x0) * NSWidth(box), (y1 - y0) * NSHeight(box));
}

static void strokeBox(NSRect rect, CGFloat line) {
    CGFloat radius = MIN(NSWidth(rect), NSHeight(rect)) / 6.0;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: rect xRadius: radius yRadius: radius];
    [path setLineWidth: line];
    [path stroke];
}

static void strokeLine(NSRect box, CGFloat line, CGFloat x0, CGFloat y0, CGFloat x1, CGFloat y1) {
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, x0, y0)];
    [path lineToPoint: at(box, x1, y1)];
    [path stroke];
}

// A box outline with the part between the fractions filled, the editor layout glyphs.
static void drawPanel(NSRect box, CGFloat line, CGFloat x0, CGFloat y0, CGFloat x1, CGFloat y1) {
    strokeBox(box, line);
    [NSBezierPath fillRect: part(NSInsetRect(box, line, line), x0, y0, x1, y1)];
}

static void drawPanelRight(NSRect box, CGFloat line) { drawPanel(box, line, 0.5, 0, 1, 1); }
static void drawPanelBottom(NSRect box, CGFloat line) { drawPanel(box, line, 0, 0, 1, 0.5); }
static void drawPanelBottomThird(NSRect box, CGFloat line) { drawPanel(box, line, 0, 0, 1, 0.33); }
static void drawPanelTopThird(NSRect box, CGFloat line) { drawPanel(box, line, 0, 0.67, 1, 1); }

// The left half filled, the right half cut in two.
static void drawPanelLeftSplit(NSRect box, CGFloat line) {
    drawPanel(box, line, 0, 0, 0.5, 1);
    strokeLine(box, line, 0.5, 0.5, 1, 0.5);
}

static void drawRectangle(NSRect box, CGFloat line) { strokeBox(part(box, 0, 0.18, 1, 0.82), line); }

static void drawRectangleRows(NSRect box, CGFloat line) {
    drawRectangle(box, line);
    strokeLine(box, line, 0, 0.5, 1, 0.5);
}

// A box with a strip of tabs along its top.
static void drawTabbar(NSRect box, CGFloat line) {
    drawRectangle(box, line);
    strokeLine(box, line, 0, 0.62, 1, 0.62);
    strokeLine(box, line, 0.2, 0.72, 0.4, 0.72);
}

static void drawSquareDashed(NSRect box, CGFloat line) {
    CGFloat dash[] = { line * 1.5, line * 1.5 };
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    NSRect square = NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: square xRadius: side / 6 yRadius: side / 6];
    [path setLineWidth: line];
    [path setLineDash: dash count: 2 phase: 0];
    [path stroke];
}

// Two boxes, the back one drawn only where the front one does not cover it; extra is 1 for a plus in the front
// box, 2 for a slash over both.
static void drawOverlap(NSRect box, CGFloat line, int extra) {
    NSBezierPath *back = strokePath(line);
    [back moveToPoint: at(box, 0.3, 0.3)];
    [back lineToPoint: at(box, 0, 0.3)];
    [back lineToPoint: at(box, 0, 1)];
    [back lineToPoint: at(box, 0.7, 1)];
    [back lineToPoint: at(box, 0.7, 0.7)];
    [back stroke];
    strokeBox(part(box, 0.3, 0, 1, 0.7), line);
    if (extra == 1) {
        strokeLine(box, line, 0.65, 0.2, 0.65, 0.5);
        strokeLine(box, line, 0.5, 0.35, 0.8, 0.35);
    } else if (extra == 2) {
        strokeLine(box, line, 0, 0, 1, 1);
    }
}

static void drawOverlapPlain(NSRect box, CGFloat line) { drawOverlap(box, line, 0); }
static void drawOverlapPlus(NSRect box, CGFloat line) { drawOverlap(box, line, 1); }
static void drawOverlapSlash(NSRect box, CGFloat line) { drawOverlap(box, line, 2); }

// A page with lines of text on it (none for a blank page).
static void drawPage(NSRect box, CGFloat line, int lines) {
    strokeBox(part(box, 0.15, 0, 0.85, 1), line);
    for (int i = 0; i < lines; i++)
        strokeLine(box, line, 0.3, 0.72 - 0.2 * i, 0.7, 0.72 - 0.2 * i);
}

static void drawPageText(NSRect box, CGFloat line) { drawPage(box, line, 3); }

// A capital A spanning the fractions x0 to x1 and height h from the baseline.
static void strokeLetterA(NSRect box, CGFloat line, CGFloat x0, CGFloat x1, CGFloat height) {
    NSBezierPath *path = strokePath(line);
    CGFloat base = 0.08;
    [path moveToPoint: at(box, x0, base)];
    [path lineToPoint: at(box, (x0 + x1) / 2, base + height)];
    [path lineToPoint: at(box, x1, base)];
    [path moveToPoint: at(box, x0 + (x1 - x0) * 0.22, base + height * 0.38)];
    [path lineToPoint: at(box, x1 - (x1 - x0) * 0.22, base + height * 0.38)];
    [path stroke];
}

static void drawSizeLarger(NSRect box, CGFloat line) {
    strokeLetterA(box, line, 0, 0.38, 0.45);
    strokeLetterA(box, line, 0.4, 1, 0.84);
}

static void drawSizeSmaller(NSRect box, CGFloat line) {
    strokeLetterA(box, line, 0, 0.6, 0.84);
    strokeLetterA(box, line, 0.64, 1, 0.45);
}

static void drawAlignHorizontalLeft(NSRect box, CGFloat line) {
    strokeLine(box, line, 0, 0, 0, 1);
    [NSBezierPath fillRect: part(box, 0.2, 0.55, 1, 0.85)];
    [NSBezierPath fillRect: part(box, 0.2, 0.15, 0.65, 0.45)];
}

// A number sign: two upright bars crossed by two flat ones.
static void drawNumber(NSRect box, CGFloat line) {
    strokeLine(box, line, 0.35, 0.05, 0.35, 0.95);
    strokeLine(box, line, 0.65, 0.05, 0.65, 0.95);
    strokeLine(box, line, 0.05, 0.35, 0.95, 0.35);
    strokeLine(box, line, 0.05, 0.65, 0.95, 0.65);
}

// An arrow head with its tip at fraction (x, y), pointing along the axis direction (dx, dy).
static void arrowHead(NSRect box, CGFloat line, CGFloat x, CGFloat y, CGFloat dx, CGFloat dy, CGFloat back) {
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, x - back * dx - back * dy, y - back * dy + back * dx)];
    [path lineToPoint: at(box, x, y)];
    [path lineToPoint: at(box, x - back * dx + back * dy, y - back * dy - back * dx)];
    [path stroke];
}

static void drawArrowsLeftRight(NSRect box, CGFloat line) {
    strokeLine(box, line, 0, 0.68, 1, 0.68);
    arrowHead(box, line, 1, 0.68, 1, 0, 0.22);
    strokeLine(box, line, 0, 0.32, 1, 0.32);
    arrowHead(box, line, 0, 0.32, -1, 0, 0.22);
}

static void drawArrowsLeftRightSquare(NSRect box, CGFloat line) {
    drawPlaceholder(box, line);
    drawArrowsLeftRight(NSInsetRect(box, NSWidth(box) * 0.2, NSHeight(box) * 0.16), line);
}

static void drawArrowsUpDown(NSRect box, CGFloat line) {
    strokeLine(box, line, 0.32, 0, 0.32, 1);
    arrowHead(box, line, 0.32, 1, 0, 1, 0.22);
    strokeLine(box, line, 0.68, 0, 0.68, 1);
    arrowHead(box, line, 0.68, 0, 0, -1, 0.22);
}

// An arrow that runs down, then turns towards the side given by direction (1 right, -1 left).
static void drawTurn(NSRect box, CGFloat line, int direction) {
    CGFloat start = direction > 0 ? 0.1 : 0.9, end = direction > 0 ? 0.9 : 0.1;
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, start, 0.95)];
    [path lineToPoint: at(box, start, 0.3)];
    [path lineToPoint: at(box, end, 0.3)];
    [path stroke];
    arrowHead(box, line, end, 0.3, direction, 0, 0.22);
}

static void drawTurnDownRight(NSRect box, CGFloat line) { drawTurn(box, line, 1); }
static void drawTurnDownLeft(NSRect box, CGFloat line) { drawTurn(box, line, -1); }

// An arrow that runs right, then turns down.
static void drawTurnRightDown(NSRect box, CGFloat line) {
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, 0.05, 0.9)];
    [path lineToPoint: at(box, 0.7, 0.9)];
    [path lineToPoint: at(box, 0.7, 0.1)];
    [path stroke];
    arrowHead(box, line, 0.7, 0.1, 0, -1, 0.22);
}

// Two arrows pointing at a line between them.
static void drawArrowsToLine(NSRect box, CGFloat line) {
    strokeLine(box, line, 0.1, 0.5, 0.9, 0.5);
    strokeLine(box, line, 0.5, 1, 0.5, 0.66);
    arrowHead(box, line, 0.5, 0.64, 0, -1, 0.16);
    strokeLine(box, line, 0.5, 0, 0.5, 0.34);
    arrowHead(box, line, 0.5, 0.36, 0, 1, 0.16);
}

// Keys as a filled plate: the black ones and the gaps between the white ones are left out.
static void drawPianoKeysInverse(NSRect box, CGFloat line) {
    NSRect plate = part(box, 0, 0.1, 1, 0.9);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: plate xRadius: line * 1.5 yRadius: line * 1.5];
    CGFloat wide = NSWidth(plate), high = NSHeight(plate), gap = MAX(0.6, line * 0.6);
    for (int i = 1; i <= 2; i++) {
        CGFloat x = NSMinX(plate) + wide * i / 3;
        [path appendBezierPathWithRect: NSMakeRect(x - wide * 0.09, NSMidY(plate) - high * 0.06, wide * 0.18, high * 0.48)];
        [path appendBezierPathWithRect: NSMakeRect(x - gap / 2, NSMinY(plate) + line, gap, high * 0.44 - line)];
    }
    [path setWindingRule: NSEvenOddWindingRule];
    [path fill];
}

// A dashed square with a question mark in it.
static void drawQuestionSquareDashed(NSRect box, CGFloat line) {
    drawSquareDashed(box, line);
    NSBezierPath *mark = strokePath(line);
    [mark moveToPoint: at(box, 0.37, 0.63)];
    [mark curveToPoint: at(box, 0.5, 0.76) controlPoint1: at(box, 0.37, 0.71) controlPoint2: at(box, 0.43, 0.76)];
    [mark curveToPoint: at(box, 0.63, 0.63) controlPoint1: at(box, 0.57, 0.76) controlPoint2: at(box, 0.63, 0.71)];
    [mark curveToPoint: at(box, 0.5, 0.41) controlPoint1: at(box, 0.63, 0.53) controlPoint2: at(box, 0.5, 0.53)];
    [mark stroke];
    NSPoint dot = at(box, 0.5, 0.27);
    [[NSBezierPath bezierPathWithOvalInRect: NSMakeRect(dot.x - line * 0.65, dot.y - line * 0.65, line * 1.3, line * 1.3)] fill];
}

// A circle (dashed when dotted) with an arrow up or down in it.
static void drawCircleArrow(NSRect box, CGFloat line, int direction, BOOL dotted) {
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    NSRect circle = NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side);
    NSBezierPath *ring = strokePath(line);
    CGFloat dash[] = { line * 1.5, line * 1.5 };
    if (dotted) {
        [ring setLineCapStyle: NSButtLineCapStyle];
        [ring setLineDash: dash count: 2 phase: 0];
    }
    [ring appendBezierPathWithOvalInRect: circle];
    [ring stroke];
    strokeLine(circle, line, 0.5, 0.25, 0.5, 0.75);
    arrowHead(circle, line, 0.5, direction > 0 ? 0.75 : 0.25, 0, direction, 0.18);
}

static void drawCircleArrowUp(NSRect box, CGFloat line) { drawCircleArrow(box, line, 1, NO); }
static void drawCircleArrowDown(NSRect box, CGFloat line) { drawCircleArrow(box, line, -1, NO); }
static void drawCircleArrowUpDotted(NSRect box, CGFloat line) { drawCircleArrow(box, line, 1, YES); }
static void drawCircleArrowDownDotted(NSRect box, CGFloat line) { drawCircleArrow(box, line, -1, YES); }

static void drawArrowToLine(NSRect box, CGFloat line) {
    strokeLine(box, line, 0.5, 0.95, 0.5, 0.3);
    arrowHead(box, line, 0.5, 0.3, 0, -1, 0.25);
    strokeLine(box, line, 0.12, 0.08, 0.88, 0.08);
}

static void drawFolderFill(NSRect box, CGFloat line) {
    NSBezierPath *path = folderPath(box, line);
    [path fill];
    [path stroke];
}

// A filled disc with a cross cut out of it (the winding rule makes the cross a hole).
static void drawXmarkCircleFill(NSRect box, CGFloat line) {
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    NSRect circle = NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side);
    static const CGFloat cross[12][2] = {
        {-1, 5}, {1, 5}, {1, 1}, {5, 1}, {5, -1}, {1, -1}, {1, -5}, {-1, -5}, {-1, -1}, {-5, -1}, {-5, 1}, {-1, 1},
    };
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path setWindingRule: NSEvenOddWindingRule];
    [path appendBezierPathWithOvalInRect: circle];
    for (int i = 0; i < 12; i++) {
        // The plus turned by 45 degrees, 0.06 of the diameter to a unit.
        CGFloat x = (cross[i][0] - cross[i][1]) * 0.7071, y = (cross[i][0] + cross[i][1]) * 0.7071;
        NSPoint point = at(circle, 0.5 + x * 0.06, 0.5 + y * 0.06);
        if (i == 0)
            [path moveToPoint: point];
        else
            [path lineToPoint: point];
    }
    [path closePath];
    [path fill];
}

// A pointer: an arrow head tilted to the upper right with a notch at its base.
static void drawLocation(NSRect box, CGFloat line) {
    NSBezierPath *path = strokePath(line);
    [path moveToPoint: at(box, 0.1, 0.45)];
    [path lineToPoint: at(box, 0.9, 0.9)];
    [path lineToPoint: at(box, 0.55, 0.1)];
    [path lineToPoint: at(box, 0.45, 0.55)];
    [path closePath];
    [path stroke];
}

// A watch face between two strap stubs.
static void drawWatch(NSRect box, CGFloat line) {
    strokeBox(part(box, 0.22, 0.2, 0.78, 0.8), line);
    for (int i = 0; i < 2; i++) {
        strokeLine(box, line, 0.35, i ? 0.2 : 0.8, 0.35, i ? 0 : 1);
        strokeLine(box, line, 0.65, i ? 0.2 : 0.8, 0.65, i ? 0 : 1);
    }
}

// A shape (0 box, 1 diamond, 2 circle) with a check (0) or a cross (1) in it.
static void drawBadge(NSRect box, CGFloat line, int shape, int mark) {
    if (shape == 0) {
        strokeBox(box, line);
    } else if (shape == 1) {
        NSBezierPath *diamond = strokePath(line);
        [diamond moveToPoint: at(box, 0.5, 1)];
        [diamond lineToPoint: at(box, 1, 0.5)];
        [diamond lineToPoint: at(box, 0.5, 0)];
        [diamond lineToPoint: at(box, 0, 0.5)];
        [diamond closePath];
        [diamond stroke];
    } else {
        CGFloat side = MIN(NSWidth(box), NSHeight(box));
        NSBezierPath *ring = strokePath(line);
        [ring appendBezierPathWithOvalInRect: NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side)];
        [ring stroke];
    }
    if (mark == 0) {
        NSBezierPath *check = strokePath(line);
        [check moveToPoint: at(box, 0.28, 0.5)];
        [check lineToPoint: at(box, 0.45, 0.32)];
        [check lineToPoint: at(box, 0.74, 0.68)];
        [check stroke];
    } else {
        strokeLine(box, line, 0.32, 0.32, 0.68, 0.68);
        strokeLine(box, line, 0.32, 0.68, 0.68, 0.32);
    }
}

static void drawCheckDiamond(NSRect box, CGFloat line) { drawBadge(box, line, 1, 0); }
static void drawCheckSeal(NSRect box, CGFloat line) { drawBadge(box, line, 2, 0); }
static void drawXDiamond(NSRect box, CGFloat line) { drawBadge(box, line, 1, 1); }
static void drawXSeal(NSRect box, CGFloat line) { drawBadge(box, line, 2, 1); }

// A path through the fractions of box, optionally closed.
static NSBezierPath *polyline(NSRect box, CGFloat line, const CGFloat (*points)[2], int count, BOOL close) {
    NSBezierPath *path = strokePath(line);
    for (int i = 0; i < count; i++) {
        NSPoint point = at(box, points[i][0], points[i][1]);
        if (i == 0)
            [path moveToPoint: point];
        else
            [path lineToPoint: point];
    }
    if (close)
        [path closePath];
    return path;
}

// A window: a rounded outline with a title bar line.
static void drawMacWindow(NSRect box, CGFloat line) {
    strokeBox(box, line);
    strokeLine(box, line, 0, 0.72, 1, 0.72);
}

// An inbox tray: a box with a high front and a notch cut in the middle of the front edge.
static void drawTray(NSRect box, CGFloat line) {
    static const CGFloat outline[6][2] = {{0, 0.45}, {0.18, 0.85}, {0.82, 0.85}, {1, 0.45}, {1, 0.1}, {0, 0.1}};
    static const CGFloat notch[6][2] = {{0, 0.45}, {0.3, 0.45}, {0.36, 0.3}, {0.64, 0.3}, {0.7, 0.45}, {1, 0.45}};
    NSBezierPath *path = polyline(box, line, outline, 6, YES);
    [path appendBezierPath: polyline(box, line, notch, 6, NO)];
    [path stroke];
}

// An archive box: a lid over a body with a handle slot.
static void drawArchiveBox(NSRect box, CGFloat line) {
    static const CGFloat lid[4][2] = {{0, 0.62}, {1, 0.62}, {1, 0.9}, {0, 0.9}};
    static const CGFloat body[4][2] = {{0.08, 0.62}, {0.08, 0.1}, {0.92, 0.1}, {0.92, 0.62}};
    NSBezierPath *path = polyline(box, line, lid, 4, YES);
    [path appendBezierPath: polyline(box, line, body, 4, NO)];
    [path moveToPoint: at(box, 0.38, 0.42)];
    [path lineToPoint: at(box, 0.62, 0.42)];
    [path stroke];
}

// A lightning bolt, filled.
static void drawBolt(NSRect box, CGFloat line) {
    static const CGFloat bolt[6][2] = {{0.58, 0.97}, {0.18, 0.48}, {0.46, 0.48}, {0.38, 0.03}, {0.82, 0.57}, {0.54, 0.57}};
    [polyline(box, line, bolt, 6, YES) fill];
}

// A payment card: a rounded outline with a stripe and a short line under it.
static void drawCreditCard(NSRect box, CGFloat line) {
    strokeBox(part(box, 0, 0.15, 1, 0.85), line);
    strokeLine(box, line, 0, 0.6, 1, 0.6);
    strokeLine(box, line, 0.12, 0.3, 0.35, 0.3);
}

// Three filled bars of different heights on a base line.
static void drawBarChart(NSRect box, CGFloat line) {
    [NSBezierPath fillRect: part(box, 0.1, 0.1, 0.3, 0.45)];
    [NSBezierPath fillRect: part(box, 0.4, 0.1, 0.6, 0.8)];
    [NSBezierPath fillRect: part(box, 0.7, 0.1, 0.9, 0.62)];
    strokeLine(box, line, 0, 0.08, 1, 0.08);
}

static void strokeOval(NSRect rect, CGFloat line) {
    NSBezierPath *ring = strokePath(line);
    [ring appendBezierPathWithOvalInRect: rect];
    [ring stroke];
}

// Four corner brackets, each just over a quarter of the box long.
static void strokeBrackets(NSRect box, CGFloat line) {
    for (int right = 0; right < 2; right++) {
        for (int top = 0; top < 2; top++) {
            CGFloat dx = right ? -0.28 : 0.28, dy = top ? -0.28 : 0.28;
            const CGFloat corner[3][2] = {{right, top + dy}, {right, top}, {right + dx, top}};
            [polyline(box, line, corner, 3, NO) stroke];
        }
    }
}

// A camera viewfinder: four corner brackets round a ring.
static void drawViewfinder(NSRect box, CGFloat line) {
    strokeBrackets(box, line);
    strokeOval(part(box, 0.33, 0.33, 0.67, 0.67), line);
}

// A play triangle beside two pause bars, filled.
static void drawPlayPause(NSRect box, CGFloat line) {
    static const CGFloat triangle[3][2] = {{0, 0.1}, {0, 0.9}, {0.46, 0.5}};
    [polyline(box, line, triangle, 3, YES) fill];
    [NSBezierPath fillRect: part(box, 0.58, 0.15, 0.72, 0.85)];
    [NSBezierPath fillRect: part(box, 0.84, 0.15, 0.98, 0.85)];
}

// The centred square of the box's shorter side.
static NSRect squareOf(NSRect box) {
    CGFloat side = MIN(NSWidth(box), NSHeight(box));
    return NSMakeRect(NSMidX(box) - side / 2, NSMidY(box) - side / 2, side, side);
}

// A line with an arrow head at each end, from (x0, y0) to (x1, y1) along a 45 degree diagonal.
static void strokeDiagonalArrows(NSRect box, CGFloat line, CGFloat x0, CGFloat y0, CGFloat x1, CGFloat y1, CGFloat back) {
    strokeLine(box, line, x0, y0, x1, y1);
    arrowHead(box, line, x1, y1, 0.7071, 0.7071, back);
    arrowHead(box, line, x0, y0, -0.7071, -0.7071, back);
}

// A four pointed star centred at fractions (x, y) with arms of fraction r, filled.
static void fillSparkle(NSRect box, CGFloat line, CGFloat x, CGFloat y, CGFloat r) {
    CGFloat k = r * 0.3;
    const CGFloat star[8][2] = {{x, y + r}, {x + k, y + k}, {x + r, y}, {x + k, y - k},
                                {x, y - r}, {x - k, y - k}, {x - r, y}, {x - k, y + k}};
    [polyline(box, line, star, 8, YES) fill];
}

// A circle with its right half filled.
static void drawAppearance(NSRect box, CGFloat line) {
    NSRect circle = squareOf(box);
    strokeOval(circle, line);
    NSBezierPath *half = [NSBezierPath bezierPath];
    [half appendBezierPathWithArcWithCenter: NSMakePoint(NSMidX(circle), NSMidY(circle)) radius: NSWidth(circle) / 2
                                 startAngle: -90 endAngle: 90 clockwise: NO];
    [half closePath];
    [half fill];
}

// A box with a double headed arrow across its middle.
static void drawSquareResize(NSRect box, CGFloat line) {
    strokeBox(box, line);
    strokeDiagonalArrows(box, line, 0.28, 0.28, 0.72, 0.72, 0.16);
}

// An arrow that ends in front of a small ring with a dot in it.
static void drawArrowToTarget(NSRect box, CGFloat line) {
    strokeLine(box, line, 0, 0.5, 0.5, 0.5);
    arrowHead(box, line, 0.5, 0.5, 1, 0, 0.2);
    strokeOval(part(box, 0.6, 0.3, 1, 0.7), line);
    [[NSBezierPath bezierPathWithOvalInRect: part(box, 0.74, 0.44, 0.86, 0.56)] fill];
}

// A speech bubble with a tail, beside two stars.
static void drawBubbleSparkles(NSRect box, CGFloat line) {
    static const CGFloat tail[3][2] = {{0.1, 0.25}, {0.1, 0.02}, {0.32, 0.25}};
    strokeBox(part(box, 0, 0.25, 0.62, 1), line);
    [polyline(box, line, tail, 3, NO) stroke];
    fillSparkle(box, line, 0.82, 0.34, 0.17);
    fillSparkle(box, line, 0.8, 0.82, 0.12);
}

// A car from the side: a body with a cabin and two filled wheels.
static void drawCar(NSRect box, CGFloat line) {
    static const CGFloat body[8][2] = {{0, 0.28}, {0, 0.5}, {0.2, 0.56}, {0.32, 0.82},
                                       {0.7, 0.82}, {0.84, 0.56}, {1, 0.5}, {1, 0.28}};
    [polyline(box, line, body, 8, YES) stroke];
    [[NSBezierPath bezierPathWithOvalInRect: part(box, 0.15, 0.13, 0.39, 0.37)] fill];
    [[NSBezierPath bezierPathWithOvalInRect: part(box, 0.61, 0.13, 0.85, 0.37)] fill];
}

// A box with a capital A in front of two lines of text.
static void drawCharacterTextbox(NSRect box, CGFloat line) {
    strokeBox(part(box, 0, 0.12, 1, 0.88), line);
    strokeLetterA(part(box, 0.1, 0.15, 0.5, 0.85), line, 0, 1, 0.7);
    strokeLine(box, line, 0.6, 0.62, 0.88, 0.62);
    strokeLine(box, line, 0.6, 0.38, 0.88, 0.38);
}

// A page with two lines of text beside a magnifying glass.
static void drawDocMagnifier(NSRect box, CGFloat line) {
    strokeBox(part(box, 0, 0.1, 0.52, 1), line);
    strokeLine(box, line, 0.1, 0.75, 0.42, 0.75);
    strokeLine(box, line, 0.1, 0.55, 0.42, 0.55);
    strokeOval(part(box, 0.62, 0.12, 0.92, 0.42), line);
    strokeLine(box, line, 0.89, 0.16, 1, 0.04);
}

// Corner brackets round a filled page.
static void drawDocViewfinderFill(NSRect box, CGFloat line) {
    strokeBrackets(box, line);
    [NSBezierPath fillRect: part(box, 0.3, 0.27, 0.7, 0.73)];
}

// A window with a title bar and a menu of two lines, one of them selected.
static void drawMenuSelection(NSRect box, CGFloat line) {
    strokeBox(box, line);
    strokeLine(box, line, 0, 0.75, 1, 0.75);
    strokeLine(box, line, 0.12, 0.6, 0.6, 0.6);
    [NSBezierPath fillRect: part(box, 0.12, 0.2, 0.88, 0.4)];
}

// A chip: a square with two pins on each side.
static void drawChip(NSRect box, CGFloat line) {
    strokeBox(part(box, 0.2, 0.2, 0.8, 0.8), line);
    for (int i = 0; i < 2; i++) {
        CGFloat pin = i ? 0.62 : 0.38;
        strokeLine(box, line, pin, 0.8, pin, 1);
        strokeLine(box, line, pin, 0.2, pin, 0);
        strokeLine(box, line, 0, pin, 0.2, pin);
        strokeLine(box, line, 0.8, pin, 1, pin);
    }
}

// A hexagon with a capital M in it.
static void drawHexagonM(NSRect box, CGFloat line) {
    static const CGFloat hexagon[6][2] = {{0.5, 1}, {0.93, 0.75}, {0.93, 0.25}, {0.5, 0}, {0.07, 0.25}, {0.07, 0.75}};
    static const CGFloat letter[5][2] = {{0.3, 0.3}, {0.3, 0.7}, {0.5, 0.48}, {0.7, 0.7}, {0.7, 0.3}};
    [polyline(box, line, hexagon, 6, YES) stroke];
    [polyline(box, line, letter, 5, NO) stroke];
}

// A brush: a handle running to the upper right and a filled head pointing to the lower left.
static void drawBrush(NSRect box, CGFloat line) {
    static const CGFloat head[5][2] = {{0.4, 0.6}, {0.6, 0.4}, {0.28, 0.14}, {0.05, 0.05}, {0.14, 0.28}};
    strokeLine(box, line, 1, 1, 0.55, 0.55);
    [polyline(box, line, head, 5, YES) fill];
}

// A radar: two rings, a sweep from the centre and a blip.
static void drawRadar(NSRect box, CGFloat line) {
    NSRect circle = squareOf(box);
    strokeOval(circle, line);
    strokeOval(part(circle, 0.25, 0.25, 0.75, 0.75), line);
    strokeLine(circle, line, 0.5, 0.5, 0.85, 0.85);
    [[NSBezierPath bezierPathWithOvalInRect: part(circle, 0.72, 0.19, 0.81, 0.28)] fill];
}

// A filled square beside an empty one, over a slider line with a knob.
static void drawSliderSquares(NSRect box, CGFloat line) {
    [NSBezierPath fillRect: part(box, 0, 0.5, 0.44, 1)];
    strokeBox(part(box, 0.56, 0.5, 1, 1), line);
    strokeLine(box, line, 0, 0.22, 1, 0.22);
    [[NSBezierPath bezierPathWithOvalInRect: part(box, 0.22, 0.1, 0.46, 0.34)] fill];
}

// Two toggle switches, the upper one on and the lower one off.
static void drawSwitches(NSRect box, CGFloat line) {
    NSRect upper = part(box, 0, 0.58, 1, 0.98), lower = part(box, 0, 0.02, 1, 0.42);
    for (int i = 0; i < 2; i++) {
        NSRect pill = i ? lower : upper;
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect: pill xRadius: NSHeight(pill) / 2 yRadius: NSHeight(pill) / 2];
        [path setLineWidth: line];
        [path stroke];
    }
    [[NSBezierPath bezierPathWithOvalInRect: part(box, 0.66, 0.64, 0.94, 0.92)] fill];
    [[NSBezierPath bezierPathWithOvalInRect: part(box, 0.06, 0.08, 0.34, 0.36)] fill];
}

// drawBolt turned on its side: the same points with x and y swapped.
static void drawBoltHorizontal(NSRect box, CGFloat line) {
    static const CGFloat bolt[6][2] = {{0.97, 0.58}, {0.48, 0.18}, {0.48, 0.46}, {0.03, 0.38}, {0.57, 0.82}, {0.57, 0.54}};
    [polyline(box, line, bolt, 6, YES) fill];
}

// R529: further symbols Logic Pro 13 shows (reported as drawn empty before).
// A die showing five: a rounded square with pips in the corners and the middle.
static void drawDieFive(NSRect box, CGFloat line) {
    NSRect square = squareOf(box);
    strokeBox(square, line);
    CGFloat pip = 0.17;
    const CGFloat centers[5][2] = {{0.28, 0.28}, {0.72, 0.28}, {0.5, 0.5}, {0.28, 0.72}, {0.72, 0.72}};
    for (int i = 0; i < 5; i++)
        [[NSBezierPath bezierPathWithOvalInRect: part(square, centers[i][0] - pip / 2, centers[i][1] - pip / 2,
                                                      centers[i][0] + pip / 2, centers[i][1] + pip / 2)] fill];
}

// A hand pointing up: the raised index finger over a closed fist with its knuckles.
static void drawHandPointUp(NSRect box, CGFloat line) {
    static const CGFloat outline[][2] = {
        {0.40, 0.55}, {0.40, 0.94}, {0.47, 1.00}, {0.54, 0.94}, {0.54, 0.58},          // index finger
        {0.62, 0.62}, {0.68, 0.58}, {0.74, 0.62}, {0.80, 0.56}, {0.84, 0.50},          // knuckles of the fist
        {0.84, 0.30}, {0.74, 0.08}, {0.70, 0.00}, {0.36, 0.00}, {0.30, 0.10},          // heel of the hand
        {0.18, 0.34}, {0.16, 0.42}, {0.22, 0.46}, {0.30, 0.38}, {0.40, 0.36},          // thumb
    };
    [polyline(box, line, outline, (int) (sizeof outline / sizeof outline[0]), YES) stroke];
    strokeLine(box, line, 0.54, 0.58, 0.54, 0.42);
    strokeLine(box, line, 0.68, 0.58, 0.68, 0.44);
}

static void drawRectanglePortrait(NSRect box, CGFloat line) { strokeBox(part(box, 0.18, 0, 0.82, 1), line); }

// The tall box with its lower half filled.
static void drawRectanglePortraitBottomHalf(NSRect box, CGFloat line) {
    NSRect tall = part(box, 0.18, 0, 0.82, 1);
    strokeBox(tall, line);
    [NSBezierPath fillRect: part(NSInsetRect(tall, line, line), 0, 0, 1, 0.5)];
}

// A wide box with two filled triangles in it pointing out to its left and right sides.
static void drawRectangleArrowsOutward(NSRect box, CGFloat line) {
    drawRectangle(box, line);
    static const CGFloat left[3][2] = {{0.12, 0.5}, {0.34, 0.34}, {0.34, 0.66}};
    static const CGFloat right[3][2] = {{0.88, 0.5}, {0.66, 0.34}, {0.66, 0.66}};
    [polyline(box, line, left, 3, YES) fill];
    [polyline(box, line, right, 3, YES) fill];
}

static const struct {
    const char *name;
    GlyphDrawer draw;
} glyphs[] = {
    { "align.horizontal.left", drawAlignHorizontalLeft },
    { "appearance", drawAppearance },
    { "applewatch", drawWatch },
    { "archivebox", drawArchiveBox },
    { "arrow.down.and.line.horizontal.and.arrow.up", drawArrowsToLine },
    { "arrow.down.circle", drawCircleArrowDown },
    { "arrow.down.circle.dotted", drawCircleArrowDownDotted },
    { "arrow.down.to.line", drawArrowToLine },
    { "arrow.left.arrow.right", drawArrowsLeftRight },
    { "pianokeys.inverse", drawPianoKeysInverse },
    { "questionmark.square.dashed", drawQuestionSquareDashed },
    { "arrow.left.arrow.right.square", drawArrowsLeftRightSquare },
    { "arrow.right.and.smalltarget", drawArrowToTarget },
    { "arrow.turn.down.left", drawTurnDownLeft },
    { "arrow.turn.down.right", drawTurnDownRight },
    { "arrow.turn.right.down", drawTurnRightDown },
    { "arrow.up.arrow.down", drawArrowsUpDown },
    { "arrow.up.circle", drawCircleArrowUp },
    { "arrow.up.circle.dotted", drawCircleArrowUpDotted },
    { "bolt", drawBolt },
    { "bolt.horizontal", drawBoltHorizontal },
    { "bubbles.and.sparkles", drawBubbleSparkles },
    { "building.columns", drawColumns },
    { "camera.viewfinder", drawViewfinder },
    { "car", drawCar },
    { "character.textbox", drawCharacterTextbox },
    { "chart.bar", drawBarChart },
    { "checkmark.diamond", drawCheckDiamond },
    { "checkmark.seal", drawCheckSeal },
    { "creditcard", drawCreditCard },
    { "die.face.5", drawDieFive },
    { "doc.text.magnifyingglass", drawDocMagnifier },
    { "document.viewfinder.fill", drawDocViewfinderFill },
    { "eject.fill", drawEjectFill },
    { "filemenu.and.selection", drawMenuSelection },
    { "folder", drawFolder },
    { "folder.fill", drawFolderFill },
    { "globe", drawNetwork },
    { "hand.point.up", drawHandPointUp },
    { "inset.filled.bottomhalf.rectangle", drawPanelBottom },
    { "inset.filled.bottomthird.square", drawPanelBottomThird },
    { "inset.filled.lefthalf.topright.bottomright.rectangle", drawPanelLeftSplit },
    { "inset.filled.righthalf.rectangle", drawPanelRight },
    { "laptopcomputer", drawLaptop },
    { "location", drawLocation },
    { "macbook.and.vision.pro", drawLaptopHeadset },
    { "macwindow", drawMacWindow },
    { "memorychip", drawChip },
    { "metal", drawHexagonM },
    { "network", drawNetwork },
    { "number", drawNumber },
    { "paintbrush.pointed", drawBrush },
    { "playpause", drawPlayPause },
    { "plus.rectangle.on.rectangle", drawOverlapPlus },
    { "plus.square", drawPlusSquare },
    { "plus.square.on.square", drawOverlapPlus },
    { "radar", drawRadar },
    { "rectangle", drawRectangle },
    { "rectangle.arrowtriangle.2.outward", drawRectangleArrowsOutward },
    { "rectangle.grid.1x2", drawRectangleRows },
    { "rectangle.on.rectangle.slash", drawOverlapSlash },
    { "rectangle.portrait", drawRectanglePortrait },
    { "rectangle.portrait.bottomhalf.filled", drawRectanglePortraitBottomHalf },
    { "rectangle.topthird.inset.filled", drawPanelTopThird },
    { "safari", drawCompass },
    { "slider.horizontal.below.square.fill.and.square", drawSliderSquares },
    { "slider.horizontal.below.square.filled.and.square", drawSliderSquares },
    { "square.dashed", drawSquareDashed },
    { "square.resize", drawSquareResize },
    { "square.stack.3d.down.right", drawOverlapPlain },
    { "switch.2", drawSwitches },
    { "tabbar.top.rectangle", drawTabbar },
    { "text.document", drawPageText },
    { "textformat.size.larger", drawSizeLarger },
    { "textformat.size.smaller", drawSizeSmaller },
    { "tray", drawTray },
    { "xmark.circle.fill", drawXmarkCircleFill },
    { "xmark.diamond", drawXDiamond },
    { "xmark.seal", drawXSeal },
};

static GlyphDrawer drawerForName(NSString *name) {
    const char *string = [name UTF8String];
    if (string == NULL)
        return NULL;
    for (size_t i = 0; i < sizeof(glyphs) / sizeof(glyphs[0]); i++)
        if (strcmp(glyphs[i].name, string) == 0)
            return glyphs[i].draw;
    return NULL;
}

static const struct {
    const char *symbol;
    const char *svg;
} adwaitaSymbols[] = {
    { "antenna.radiowaves.left.and.right", "network-wireless-signal-excellent-symbolic" },
    { "apple.intelligence", "star-new-symbolic" },
    { "apple.terminal", "utilities-terminal-symbolic" },
    { "appstore", "system-software-install-symbolic" },
    { "appstore.app.fill", "system-software-install-symbolic" },
    { "arrow.clockwise", "view-refresh-symbolic" },
    { "arrow.counterclockwise", "edit-undo-symbolic" },
    { "arrow.down.left.and.arrow.up.right", "view-fullscreen-symbolic" },
    { "arrow.trianglehead.2.clockwise.rotate.90", "view-refresh-symbolic" },
    { "arrow.up.and.down.text.horizontal", "view-sort-descending-symbolic" },
    { "arrow.up.forward.app", "focus-windows-symbolic" },
    { "arrow.up.forward.app.fill", "focus-windows-symbolic" },
    { "arrow.up.forward.square", "focus-windows-symbolic" },
    { "arrow.up.right", "go-next-symbolic" },
    { "arrow.up.right.square", "focus-windows-symbolic" },
    { "arrow.uturn.backward", "edit-undo-symbolic" },
    { "arrow.uturn.forward", "edit-redo-symbolic" },
    { "bold", "format-text-bold-symbolic" },
    { "bold.italic.underline", "format-text-bold-symbolic" },
    { "book", "user-bookmarks-symbolic" },
    { "book.closed", "user-bookmarks-symbolic" },
    { "book.closed.fill", "user-bookmarks-symbolic" },
    { "bookmark", "user-bookmarks-symbolic" },
    { "bookmark.fill", "user-bookmarks-symbolic" },
    { "bubble.left.and.bubble.right", "chat-message-new-symbolic" },
    { "checkmark", "checkbox-checked-symbolic" },
    { "checkmark.circle", "checkbox-checked-symbolic" },
    { "checkmark.square", "checkbox-checked-symbolic" },
    { "chevron.backward", "go-previous-symbolic" },
    { "chevron.compact.right", "go-next-symbolic" },
    { "chevron.down", "go-down-symbolic" },
    { "chevron.forward", "go-next-symbolic" },
    { "chevron.left", "go-previous-symbolic" },
    { "chevron.right", "go-next-symbolic" },
    { "chevron.right.2", "go-next-symbolic" },
    { "chevron.up", "go-up-symbolic" },
    { "clock", "preferences-system-time-symbolic" },
    { "delete.left", "edit-clear-symbolic" },
    { "doc", "document-new-symbolic" },
    { "doc.badge.gearshape", "preferences-system-symbolic" },
    { "doc.badge.gearshape.fill", "preferences-system-symbolic" },
    { "doc.badge.plus", "document-new-symbolic" },
    { "doc.on.doc", "edit-copy-symbolic" },
    { "doc.plaintext", "document-new-symbolic" },
    { "doc.text", "document-new-symbolic" },
    { "document", "text-x-generic-symbolic" },
    { "document.on.clipboard", "edit-paste-symbolic" },
    { "document.on.document", "edit-copy-symbolic" },
    { "ellipsis", "view-more-horizontal-symbolic" },
    { "ellipsis.circle", "view-more-horizontal-symbolic" },
    { "ellipsis.rectangle", "view-more-horizontal-symbolic" },
    { "ellipsis.rectangle.fill", "view-more-horizontal-symbolic" },
    { "envelope", "mail-unread-symbolic" },
    { "envelope.open", "mail-read-symbolic" },
    { "exclamationmark.triangle", "dialog-warning-symbolic" },
    { "eye", "view-reveal-symbolic" },
    { "eye.slash", "view-conceal-symbolic" },
    { "eyeglasses", "view-reveal-symbolic" },
    { "finder", "system-file-manager-symbolic" },
    { "flag", "emoji-flags-symbolic" },
    { "folder.badge.plus", "folder-new-symbolic" },
    { "gear", "preferences-system-symbolic" },
    { "gearshape", "preferences-system-symbolic" },
    { "gearshape.2", "preferences-system-symbolic" },
    { "gearshape.fill", "preferences-system-symbolic" },
    { "info", "dialog-information-symbolic" },
    { "info.circle", "dialog-information-symbolic" },
    { "info.circle.fill", "dialog-information-symbolic" },
    { "italic", "format-text-italic-symbolic" },
    { "link", "insert-link-symbolic" },
    { "list", "view-list-symbolic" },
    { "list.bullet", "view-list-bullet-symbolic" },
    { "list.dash", "view-list-symbolic" },
    { "lock", "system-lock-screen-symbolic" },
    { "lock.open", "changes-allow-symbolic" },
    { "macwindow.badge.plus", "window-new-symbolic" },
    { "macwindow.stack", "focus-windows-symbolic" },
    { "magnifyingglass", "system-search-symbolic" },
    // The search glass without the enclosure.
    { "magnifyingglass.circle", "system-search-symbolic" },
    { "minus", "list-remove-symbolic" },
    { "minus.circle", "list-remove-symbolic" },
    { "minus.magnifyingglass", "zoom-out-symbolic" },
    { "paperclip", "mail-attachment-symbolic" },
    { "pause", "media-playback-pause-symbolic" },
    { "pause.fill", "media-playback-pause-symbolic" },
    { "pencil", "document-edit-symbolic" },
    { "person.wave.2", "avatar-default-symbolic" },
    { "photo", "image-x-generic-symbolic" },
    { "pin", "view-pin-symbolic" },
    { "play", "media-playback-start-symbolic" },
    { "play.fill", "media-playback-start-symbolic" },
    { "plus", "list-add-symbolic" },
    { "plus.circle", "list-add-symbolic" },
    { "plus.magnifyingglass", "zoom-in-symbolic" },
    { "plus.rectangle", "list-add-symbolic" },
    { "plus.square.dashed", "list-add-symbolic" },
    { "point.3.connected.trianglepath.dotted", "network-workgroup-symbolic" },
    { "printer", "document-print-symbolic" },
    { "questionmark.circle", "system-help-symbolic" },
    { "questionmark.diamond", "system-help-symbolic" },
    { "record", "media-record-symbolic" },
    { "rectangle.split.3x1", "view-dual-symbolic" },
    { "share", "document-send-symbolic" },
    { "shippingbox", "package-x-generic-symbolic" },
    { "sidebar", "sidebar-show-symbolic" },
    { "sidebar.leading", "sidebar-show-symbolic" },
    { "sidebar.left", "sidebar-show-symbolic" },
    { "sidebar.right", "sidebar-show-right-symbolic" },
    { "sidebar.trailing", "sidebar-show-right-symbolic" },
    { "sparkles", "star-new-symbolic" },
    { "square.and.arrow.down", "folder-download-symbolic" },
    { "square.and.arrow.up", "document-send-symbolic" },
    { "square.and.pencil", "document-edit-symbolic" },
    { "square.grid.2x2", "view-grid-symbolic" },
    { "square.grid.3x2", "view-grid-symbolic" },
    { "square.grid.3x3", "view-app-grid-symbolic" },
    { "star", "starred-symbolic" },
    { "star.fill", "starred-symbolic" },
    { "stop", "media-playback-stop-symbolic" },
    { "stop.fill", "media-playback-stop-symbolic" },
    { "tag", "bookmark-new-symbolic" },
    { "target", "find-location-symbolic" },
    { "terminal", "utilities-terminal-symbolic" },
    { "terminal.fill", "utilities-terminal-symbolic" },
    { "text.alignleft", "format-justify-left-symbolic" },
    { "text.book.closed", "user-bookmarks-symbolic" },
    { "text.page", "document-new-symbolic" },
    { "text.quote", "format-text-rich-symbolic" },
    { "textformat", "format-text-rich-symbolic" },
    { "trash", "user-trash-symbolic" },
    { "trash.fill", "user-trash-symbolic" },
    { "tray.and.arrow.down", "folder-download-symbolic" },
    { "uiwindow.split.2x1", "view-dual-symbolic" },
    { "underline", "format-text-underline-symbolic" },
    { "wrench.and.screwdriver", "preferences-other-symbolic" },
    { "xmark", "window-close-symbolic" },
    { "xmark.circle", "window-close-symbolic" },
    { "xmark.octagon", "dialog-error-symbolic" },
};

static const struct {
    const char *symbol;
    const char *svg;
} tablerSymbols[] = {
    { "atom", "tabler-atom" },
    { "line.3.horizontal.decrease", "tabler-filter" },
    // The enclosure is not drawn, as for the other circle names.
    { "line.3.horizontal.decrease.circle", "tabler-filter" },
    { "ruler", "tabler-ruler-2" },
    { "square.stack.3d.up", "tabler-stack-2" },
    { "text.viewfinder", "tabler-text-scan-2" },
};

static const char *svgNameForSymbol(NSString *name) {
    const char *string = [name UTF8String];
    if (string == NULL)
        return NULL;
    for (size_t i = 0; i < sizeof(adwaitaSymbols) / sizeof(adwaitaSymbols[0]); i++)
        if (strcmp(adwaitaSymbols[i].symbol, string) == 0)
            return adwaitaSymbols[i].svg;
    for (size_t i = 0; i < sizeof(tablerSymbols) / sizeof(tablerSymbols[0]); i++)
        if (strcmp(tablerSymbols[i].symbol, string) == 0)
            return tablerSymbols[i].svg;
    // LogicBridge: further substitutes are data, not code: SystemSymbols/LBSymbolMap.plist maps a symbol name to the
    // name of an SVG in the same directory (Tabler icons, MIT), so coverage grows without a rebuild.
    static NSDictionary *extra = nil;
    static BOOL loaded = NO;
    @synchronized([NSImage class]) {
        if (!loaded) {
            loaded = YES;
            NSString *path = [[NSBundle bundleForClass: [NSImage class]] pathForResource: @"LBSymbolMap"
                                                                                  ofType: @"plist"
                                                                             inDirectory: @"SystemSymbols"];
            if (path != nil)
                extra = [[NSDictionary alloc] initWithContentsOfFile: path];
        }
    }
    NSString *mapped = [extra objectForKey: name];
    if ([mapped isKindOfClass: [NSString class]])
        return [mapped UTF8String];
    return NULL;
}

static NSData *svgDataForName(const char *svgName) {
    static NSMutableDictionary *cache = nil;
    @synchronized([NSImage class]) {
        if (cache == nil)
            cache = [[NSMutableDictionary alloc] init];
        NSString *key = [NSString stringWithUTF8String: svgName];
        id cached = [cache objectForKey: key];
        if (cached != nil)
            return cached == (id) [NSNull null] ? nil : cached;
        NSBundle *bundle = [NSBundle bundleForClass: [NSImage class]];
        NSString *path = [bundle pathForResource: key ofType: @"svg" inDirectory: @"SystemSymbols"];
        NSData *data = path ? [NSData dataWithContentsOfFile: path] : nil;
        // LogicBridge: the redo arrow is the undo arrow mirrored (16 x 16 view box).
        if (data == nil && strcmp(svgName, "edit-redo-symbolic") == 0 && (data = svgDataForName("edit-undo-symbolic")) != nil) {
            NSMutableString *svg = [[[objc_getClass("NSMutableString") alloc] initWithData: data encoding: NSUTF8StringEncoding] autorelease];
            NSUInteger replaced = [svg replaceOccurrencesOfString: @"<path " withString: @"<path transform=\"matrix(-1 0 0 1 16 0)\" "
                                                          options: 0 range: NSMakeRange(0, [svg length])];
            data = replaced > 0 ? [svg dataUsingEncoding: NSUTF8StringEncoding] : nil;
        }
        [cache setObject: data ? (id) data : (id) [NSNull null] forKey: key];
        return data;
    }
}

static NSBitmapImageRep *renderedRepForSymbol(const char *svgName, NSSize size) {
    static NSMutableDictionary *repCache = nil;
    @synchronized([NSImage class]) {
        if (repCache == nil)
            repCache = [[NSMutableDictionary alloc] init];
        NSString *key = [NSString stringWithFormat: @"%s:%.0fx%.0f", svgName, size.width, size.height];
        id cached = [repCache objectForKey: key];
        if (cached != nil)
            return cached == (id) [NSNull null] ? nil : cached;
        NSData *data = svgDataForName(svgName);
        NSBitmapImageRep *rep = data != nil ? NSRenderSVGData(data, size, 2.0) : nil;
        [repCache setObject: rep ? (id) rep : (id) [NSNull null] forKey: key];
        return rep;
    }
}

BOOL NSImageSymbolHasGlyph(NSString *name) {
    return drawerForName(name) != NULL || svgNameForSymbol(name) != NULL;
}

// Draws the symbol in black into rect; the image is a template, so drawing
// tints it.
void NSImageSymbolDrawGlyph(NSString *name, NSRect rect) {
    GlyphDrawer draw = drawerForName(name);
    if (draw != NULL) {
        CGFloat line = MAX(1.0, floor(NSWidth(rect) / 12.0));
        NSRect box = NSInsetRect(rect, line * 1.5, line * 1.5);
        [[NSColor blackColor] set];
        draw(box, line);
        return;
    }
    const char *svgName = svgNameForSymbol(name);
    if (svgName != NULL) {
        NSBitmapImageRep *rep = renderedRepForSymbol(svgName, rect.size);
        if (rep != nil) {
            [rep drawInRect: rect];
            return;
        }
    }
    CGFloat line = MAX(1.0, floor(NSWidth(rect) / 12.0));
    NSRect box = NSInsetRect(rect, line * 1.5, line * 1.5);
    [[NSColor blackColor] set];
    drawPlaceholder(box, line);
}


// LogicBridge: original symbol artwork. When the user has installed their own copy of Apple's symbol font (it is not part
// of this project and never shipped with it) together with SystemSymbols/SFSymbolMap.plist, a table "symbol name ->
// Unicode code point", a symbol is drawn from that font. Every name the table or the font does not have keeps the
// substitute drawings above. The font's regular weight is used for every configuration (its weight axis is not applied).
static NSDictionary *symbolFontMap(void) {
    static NSDictionary *map = nil;
    static BOOL loaded = NO;
    @synchronized([NSImage class]) {
        if (!loaded) {
            loaded = YES;
            NSString *path = [[NSBundle bundleForClass: [NSImage class]] pathForResource: @"SFSymbolMap"
                                                                                  ofType: @"plist"
                                                                             inDirectory: @"SystemSymbols"];
            if (path != nil)
                map = [[NSDictionary alloc] initWithContentsOfFile: path];
        }
    }
    return map;
}

#define SYMBOL_FONT_SIZE 100.0

static CTFontRef symbolFont(void) {
    static CTFontRef font = NULL;
    static BOOL tried = NO;
    @synchronized([NSImage class]) {
        if (!tried) {
            tried = YES;
            // the symbol font of macOS where the user has put it, else our own free drawings (schriften/mksymbols.py)
            static const struct { NSString *name, *part; } fonts[] = { { @".SFSymbolsFallback-Regular", @"SFSymbols" }, { @"LBSymbols-Regular", @"LBSymbols" } };
            for (size_t i = 0; i < sizeof fonts / sizeof *fonts && font == NULL; i++) {
                CTFontRef candidate = CTFontCreateWithName((CFStringRef) fonts[i].name, SYMBOL_FONT_SIZE, NULL);
                if (candidate == NULL)
                    continue;
                // a name the system does not have gives some other font; only a symbol font itself will do
                CFStringRef name = CTFontCopyPostScriptName(candidate);
                BOOL right = name != NULL && [(NSString *) name rangeOfString: fonts[i].part].location != NSNotFound;
                if (name != NULL)
                    CFRelease(name);
                if (right)
                    font = candidate;
                else
                    CFRelease(candidate);
                if (font != NULL)
                    NSLog(@"LB_SYMBOL symbol font %@", fonts[i].name);
            }
            if (font == NULL)
                NSLog(@"LB_SYMBOL no symbol font; substitutes are drawn");
        }
    }
    return font;
}

// Names later than the table: where the same font has them (found by looking at its glyphs; work/r545 of LogicBridge).
static const struct { const char *name; uint32_t code; } laterSymbols[] = {
    { "arrow.backward", 0x100C0C }, { "arrow.backward.circle", 0x100C0D }, { "arrow.backward.circle.fill", 0x100C0E },
    { "arrow.backward.square", 0x100C0F }, { "arrow.backward.square.fill", 0x100C10 }, { "arrow.backward.to.line", 0x10108B },
    { "arrow.down.backward", 0x100C43 }, { "arrow.down.backward.circle", 0x100C44 }, { "arrow.down.backward.circle.fill", 0x100C45 },
    { "arrow.down.backward.square", 0x100C46 }, { "arrow.down.backward.square.fill", 0x100C47 }, { "arrow.down.forward", 0x100C48 },
    { "arrow.down.forward.and.arrow.up.backward", 0x100C7B }, { "arrow.down.forward.and.arrow.up.backward.circle", 0x100C7C },
    { "arrow.down.forward.and.arrow.up.backward.circle.fill", 0x100C7D }, { "arrow.down.forward.circle", 0x100C49 },
    { "arrow.down.forward.circle.fill", 0x100C4A }, { "arrow.down.forward.square", 0x100C4B }, { "arrow.down.forward.square.fill", 0x100C4C },
    { "arrow.forward", 0x100C11 }, { "arrow.forward.circle", 0x100C12 }, { "arrow.forward.circle.fill", 0x100C13 },
    { "arrow.forward.square", 0x100C14 }, { "arrow.forward.square.fill", 0x100C15 }, { "arrow.forward.to.line", 0x10108F },
    { "arrow.up.backward", 0x100C39 }, { "arrow.up.backward.and.arrow.down.forward", 0x100C76 },
    { "arrow.up.backward.and.arrow.down.forward.circle", 0x100C77 }, { "arrow.up.backward.and.arrow.down.forward.circle.fill", 0x100C78 },
    { "arrow.up.backward.circle", 0x100C3A }, { "arrow.up.backward.circle.fill", 0x100C3B }, { "arrow.up.backward.square", 0x100C3C },
    { "arrow.up.backward.square.fill", 0x100C3D }, { "arrow.up.forward", 0x100C3E }, { "arrow.up.forward.app", 0x100BB5 },
    { "arrow.up.forward.app.fill", 0x100BB6 }, { "arrow.up.forward.circle", 0x100C3F }, { "arrow.up.forward.circle.fill", 0x100C40 },
    { "arrow.up.forward.square", 0x100C41 }, { "arrow.up.forward.square.fill", 0x100C42 }, { "arrow.uturn.backward", 0x100C4D },
    { "arrow.uturn.backward.circle", 0x100C4E }, { "arrow.uturn.backward.circle.badge.ellipsis", 0x100C50 },
    { "arrow.uturn.backward.circle.fill", 0x100C4F }, { "arrow.uturn.backward.square", 0x100C51 }, { "arrow.uturn.backward.square.fill", 0x100C52 },
    { "arrow.uturn.forward", 0x100C53 }, { "arrow.uturn.forward.circle", 0x100C54 }, { "arrow.uturn.forward.circle.fill", 0x100C55 },
    { "arrow.uturn.forward.square", 0x100C56 }, { "arrow.uturn.forward.square.fill", 0x100C57 }, { "arrowtriangle.backward", 0x100C00 },
    { "arrowtriangle.backward.circle", 0x100C02 }, { "arrowtriangle.backward.circle.fill", 0x100C03 }, { "arrowtriangle.backward.fill", 0x100C01 },
    { "arrowtriangle.backward.square", 0x100C04 }, { "arrowtriangle.backward.square.fill", 0x100C05 }, { "arrowtriangle.forward", 0x100C06 },
    { "arrowtriangle.forward.circle", 0x100C08 }, { "arrowtriangle.forward.circle.fill", 0x100C09 }, { "arrowtriangle.forward.fill", 0x100C07 },
    { "arrowtriangle.forward.square", 0x100C0A }, { "arrowtriangle.forward.square.fill", 0x100C0B }, { "atom", 0x100B1A },
    { "backward.circle", 0x100E83 }, { "backward.circle.fill", 0x100E84 }, { "book.closed", 0x10091E }, { "book.closed.fill", 0x10091F },
    { "building.columns", 0x100928 }, { "building.columns.fill", 0x100929 }, { "checkmark.diamond", 0x10105A },
    { "checkmark.diamond.fill", 0x10105B }, { "chevron.backward", 0x100BF6 }, { "chevron.backward.circle", 0x100BF7 },
    { "chevron.backward.circle.fill", 0x100BF8 }, { "chevron.backward.square", 0x100BF9 }, { "chevron.backward.square.fill", 0x100BFA },
    { "chevron.forward", 0x100BFB }, { "chevron.forward.circle", 0x100BFC }, { "chevron.forward.circle.fill", 0x100BFD },
    { "chevron.forward.square", 0x100BFE }, { "chevron.forward.square.fill", 0x100BFF }, { "clock.arrow.circlepath", 0x1008D4 }, { "cpu", 0x100AE5 },
    { "delete.backward", 0x101088 }, { "delete.backward.fill", 0x101089 }, { "delete.forward", 0x101092 }, { "delete.forward.fill", 0x101093 },
    { "diamond", 0x1007C8 }, { "diamond.fill", 0x1007C9 }, { "display", 0x1008B9 }, { "doc.badge.gearshape", 0x100A5A },
    { "doc.badge.gearshape.fill", 0x100A5B }, { "doc.badge.plus", 0x1008D7 }, { "ellipsis.rectangle", 0x100829 },
    { "ellipsis.rectangle.fill", 0x10082A }, { "folder.badge.gearshape", 0x1008CD }, { "folder.badge.gearshape.fill", 0x1008CE },
    { "folder.badge.questionmark", 0x1009C6 }, { "folder.badge.questionmark.fill", 0x1009C7 }, { "forward.circle", 0x100E85 },
    { "forward.circle.fill", 0x100E86 }, { "gearshape", 0x1008CB }, { "gearshape.2", 0x10094E }, { "gearshape.2.fill", 0x10094F },
    { "gearshape.fill", 0x1008CC }, { "hand.point.up", 0x100939 }, { "hand.point.up.fill", 0x10093A }, { "infinity.circle", 0x100D4F },
    { "infinity.circle.fill", 0x100D50 }, { "keyboard.chevron.compact.left", 0x1008ED }, { "list.bullet.rectangle", 0x100A73 },
    { "list.bullet.rectangle.fill", 0x100EBF }, { "list.bullet.rectangle.portrait", 0x100E72 }, { "list.bullet.rectangle.portrait.fill", 0x100E73 },
    { "macwindow.badge.plus", 0x1008D9 }, { "memorychip", 0x100AE6 }, { "mic.badge.plus", 0x100E81 }, { "mic.fill.badge.plus", 0x100E82 },
    { "network", 0x100906 }, { "octagon", 0x1007CA }, { "octagon.fill", 0x1007CB }, { "paintbrush.pointed", 0x1008F6 },
    { "paintbrush.pointed.fill", 0x1008F7 }, { "person.fill.checkmark", 0x100BE7 }, { "person.fill.questionmark", 0x100BE9 },
    { "person.fill.xmark", 0x100BE8 }, { "person.wave.2", 0x100F8C }, { "person.wave.2.fill", 0x100F8D }, { "pianokeys", 0x1007FD },
    { "playpause.circle", 0x10169E }, { "playpause.circle.fill", 0x10169F }, { "plus.square.dashed", 0x100D25 }, { "power.circle", 0x100DC3 },
    { "power.circle.fill", 0x100DC4 }, { "rectangle.portrait", 0x1007CF }, { "rectangle.portrait.fill", 0x1007D0 }, { "repeat.1.circle", 0x100D4D },
    { "repeat.1.circle.fill", 0x100D4E }, { "repeat.circle", 0x100D4B }, { "repeat.circle.fill", 0x100D4C }, { "ruler", 0x1007C0 },
    { "ruler.fill", 0x1007C1 }, { "screwdriver", 0x100908 }, { "screwdriver.fill", 0x100909 }, { "scroll", 0x10090F }, { "scroll.fill", 0x100910 },
    { "shuffle.circle", 0x100D49 }, { "shuffle.circle.fill", 0x100D4A }, { "sidebar.leading", 0x100C31 }, { "sidebar.trailing", 0x100C32 },
    { "slider.vertical.3", 0x1007F2 }, { "snowflake.circle", 0x1011CC }, { "snowflake.circle.fill", 0x1011CD }, { "speaker.circle", 0x100EC1 },
    { "speaker.circle.fill", 0x100EC2 }, { "speaker.minus", 0x10170C }, { "speaker.minus.fill", 0x10170D }, { "speaker.plus", 0x10170A },
    { "speaker.plus.fill", 0x10170B }, { "speaker.wave.2.circle", 0x100951 }, { "speaker.wave.2.circle.fill", 0x100952 },
    { "square.2.stack.3d", 0x100BED }, { "square.2.stack.3d.bottom.fill", 0x100BEF }, { "square.2.stack.3d.top.fill", 0x100BEE },
    { "square.3.stack.3d", 0x100BF0 }, { "square.3.stack.3d.bottom.fill", 0x100BF3 }, { "square.3.stack.3d.middle.fill", 0x100BF2 },
    { "square.3.stack.3d.top.fill", 0x100BF1 }, { "square.grid.3x3", 0x1009B2 }, { "square.grid.3x3.fill", 0x1009B3 },
    { "square.grid.3x3.square", 0x100AD0 }, { "star.square", 0x100827 }, { "star.square.fill", 0x100828 }, { "terminal", 0x100A7C },
    { "terminal.fill", 0x100A8F }, { "text.book.closed", 0x100AD7 }, { "text.book.closed.fill", 0x100AD8 }, { "text.magnifyingglass", 0x100B65 },
    { "text.viewfinder", 0x100E43 }, { "waveform.badge.exclamationmark", 0x100EFD }, { "waveform.badge.magnifyingglass", 0x100EFE },
    { "waveform.badge.mic", 0x1010E8 }, { "waveform.badge.minus", 0x100E37 }, { "waveform.badge.plus", 0x100E36 }, { "waveform.slash", 0x1013CF },
    { "wrench.and.screwdriver", 0x10090A }, { "wrench.and.screwdriver.fill", 0x10090B }, { "xmark.diamond", 0x100883 },
    { "xmark.diamond.fill", 0x100884 },
};

// Symbols that got another name; the drawing stayed.
static const struct { const char *from, *to; } renamedSymbols[] = {
    { "speaker.wave.1", "speaker.1" }, { "speaker.wave.2", "speaker.2" }, { "speaker.wave.3", "speaker.3" },
    { "line.3.horizontal", "line.horizontal.3" }, { "text.document", "doc.text" }, { "document", "doc" }, { "metronome.fill", "metronome" }, { "arrow.triangle.2.circlepath", "arrow.2.circlepath" },
};

static NSNumber *symbolCode(NSString *name) {
    NSNumber *code = [symbolFontMap() objectForKey: name];
    const char *string = [name UTF8String];
    if (code != nil || string == NULL)
        return code;
    for (size_t i = 0; i < sizeof laterSymbols / sizeof *laterSymbols; i++)
        if (strcmp(laterSymbols[i].name, string) == 0)
            return [NSNumber numberWithUnsignedInt: laterSymbols[i].code];
    for (size_t i = 0; i < sizeof renamedSymbols / sizeof *renamedSymbols; i++) {
        size_t length = strlen(renamedSymbols[i].from);
        if (strncmp(string, renamedSymbols[i].from, length) == 0 && (string[length] == '.' || string[length] == 0)) {
            NSString *older = [NSString stringWithFormat: @"%s%s", renamedSymbols[i].to, string + length];
            if ([[symbolFontMap() objectForKey: older] isKindOfClass: [NSNumber class]])
                return [symbolFontMap() objectForKey: older];
        }
    }
    return nil;
}

// The glyph of a symbol name in the symbol font, 0 when the font or the name is not there.
// "power.circle.fill#inside" is what stands in the filled shape (LogicBridge R566: a symbol drawn in two colours has its sign in the first and the shape in the second).
#define INSIDE @"#inside"
static CGGlyph symbolFontGlyph(NSString *name, CTFontRef *fontOut) {
    if ([name hasSuffix: INSIDE])
        name = [name substringToIndex: [name length] - [INSIDE length]];
    NSNumber *code = symbolCode(name);
    if (![code isKindOfClass: [NSNumber class]])
        return 0;
    CTFontRef font = symbolFont();
    if (font == NULL)
        return 0;
    uint32_t point = (uint32_t) [code unsignedIntValue];
    UniChar units[2];
    CGGlyph glyphs[2] = { 0, 0 };
    CFIndex count = 1;
    if (point >= 0x10000) {
        point -= 0x10000;
        units[0] = (UniChar) (0xD800 + (point >> 10));
        units[1] = (UniChar) (0xDC00 + (point & 0x3FF));
        count = 2;
    } else {
        units[0] = (UniChar) point;
    }
    CTFontGetGlyphsForCharacters(font, units, glyphs, count);
    if (fontOut != NULL)
        *fontOut = font;
    return glyphs[0];
}

// The size of the symbol's artwork at a point size (the glyph's bounds), NO when it is not in the symbol font.
BOOL NSImageSymbolFontSize(NSString *name, CGFloat pointSize, NSSize *size) {
    CTFontRef font = NULL;
    CGGlyph glyph = symbolFontGlyph(name, &font);
    if (glyph == 0)
        return NO;
    CGRect bounds = CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, &glyph, NULL, 1);
    if (CGRectIsNull(bounds) || bounds.size.width <= 0 || bounds.size.height <= 0)
        return NO;
    CGFloat scale = pointSize / SYMBOL_FONT_SIZE;
    if (size != NULL)
        *size = NSMakeSize(MAX(1.0, ceil(bounds.size.width * scale)), MAX(1.0, ceil(bounds.size.height * scale)));
    return YES;
}

// The outlines of a glyph one after the other; the one around all others is left out.
typedef struct { CGMutablePathRef now, inside, outer; CGFloat most; CGPoint at; } contours;
static void addElement(void *info, const CGPathElement *e) {
    CGMutablePathRef path = info;
    const CGPoint *p = e->points;
    if (e->type == kCGPathElementMoveToPoint)
        CGPathMoveToPoint(path, NULL, p[0].x, p[0].y);
    else if (e->type == kCGPathElementAddLineToPoint)
        CGPathAddLineToPoint(path, NULL, p[0].x, p[0].y);
    else if (e->type == kCGPathElementAddCurveToPoint)
        CGPathAddCurveToPoint(path, NULL, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y);
    else
        CGPathCloseSubpath(path);
}
static void contourDone(contours *c) {
    if (c->now == NULL)
        return;
    CGRect box = CGPathGetBoundingBox(c->now);
    CGFloat area = box.size.width * box.size.height;
    CGMutablePathRef in = c->now;
    if (c->outer == NULL || area > c->most) {
        in = c->outer;
        c->outer = c->now;
        c->most = area;
    }
    if (in != NULL) {
        CGPathApply(in, c->inside, addElement);
        CGPathRelease(in);
    }
    c->now = NULL;
}
static void contourElement(void *info, const CGPathElement *e) {
    contours *c = info;
    if (e->type == kCGPathElementMoveToPoint) {
        contourDone(c);
        c->now = CGPathCreateMutable();
    }
    if (c->now == NULL || e->type == kCGPathElementCloseSubpath) {
        if (c->now != NULL)
            CGPathCloseSubpath(c->now);
        return;
    }
    const CGPoint *p = e->points, a = c->at;
    if (e->type == kCGPathElementAddQuadCurveToPoint)
        CGPathAddCurveToPoint(c->now, NULL, (a.x + 2 * p[0].x) / 3, (a.y + 2 * p[0].y) / 3,
                              (p[1].x + 2 * p[0].x) / 3, (p[1].y + 2 * p[0].y) / 3, p[1].x, p[1].y);
    else
        addElement(c->now, e);
    c->at = p[e->type == kCGPathElementAddCurveToPoint ? 2 : e->type == kCGPathElementAddQuadCurveToPoint ? 1 : 0];
}
static CGPathRef insideOfShape(CGPathRef path) {
    contours c = { NULL, CGPathCreateMutable(), NULL, 0 };
    CGPathApply(path, &c, contourElement);
    contourDone(&c);
    if (c.outer != NULL)
        CGPathRelease(c.outer);
    return c.inside;
}

BOOL NSImageSymbolFontDraw(NSString *name, NSRect rect) {
    CTFontRef font = NULL;
    CGGlyph glyph = symbolFontGlyph(name, &font);
    if (glyph == 0)
        return NO;
    CGRect bounds = CTFontGetBoundingRectsForGlyphs(font, kCTFontOrientationHorizontal, &glyph, NULL, 1);
    if (CGRectIsNull(bounds) || bounds.size.width <= 0 || bounds.size.height <= 0)
        return NO;
    CGPathRef path = CTFontCreatePathForGlyph(font, glyph, NULL);
    if (path == NULL)
        return NO;
    if ([name hasSuffix: INSIDE]) {
        CGPathRef inside = insideOfShape(path);
        CGPathRelease(path);
        path = inside;
    }
    CGContextRef context = (CGContextRef) [[NSGraphicsContext currentContext] graphicsPort];
    if (context == NULL) {
        CGPathRelease(path);
        return NO;
    }
    CGFloat scale = MIN(NSWidth(rect) / bounds.size.width, NSHeight(rect) / bounds.size.height);
    CGContextSaveGState(context);
    CGContextTranslateCTM(context, NSMidX(rect) - (bounds.origin.x + bounds.size.width / 2) * scale,
                          NSMidY(rect) - (bounds.origin.y + bounds.size.height / 2) * scale);
    CGContextScaleCTM(context, scale, scale);
    CGContextAddPath(context, path);
    CGContextSetRGBFillColor(context, 0, 0, 0, 1);
    CGContextFillPath(context);
    CGContextRestoreGState(context);
    CGPathRelease(path);
    return YES;
}
