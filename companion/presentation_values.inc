// LogicBridge (R583): the values of an animated layer come from animation_values.m.
#include "animation_values.h"
// LogicBridge: a layer without animations has its model values on screen; they are read through the properties,
// not key-value coding, which boxes every value (this runs for each layer of each frame).
static inline BOOL lbStill(CALayer *layer) {
    return ![layer _lbHasAnimations];
}

static CGFloat interpolateFloatInLayerKey(CALayer *layer, NSString *key,
                                          CFTimeInterval currentTime)
{
    const BOOL still = lbStill(layer);
    if (still && [key isEqualToString: @"opacity"])
        return layer.opacity;
    double value = [key isEqualToString: @"zPosition"] ? layer.zPosition : [[layer valueForKey: key] doubleValue];
    if (!still)
        LBAnimatedNumbers(layer, [key UTF8String], LBNumber, currentTime, &value);
    return value;
}

static CGPoint interpolatePointInLayerKey(CALayer *layer, NSString *key,
                                          CFTimeInterval currentTime)
{
    CGPoint value = [key isEqualToString: @"position"] ? layer.position
            : [key isEqualToString: @"anchorPoint"] ? layer.anchorPoint : [[layer valueForKey: key] pointValue];
    if (!lbStill(layer))
        LBAnimatedNumbers(layer, [key UTF8String], LBPair, currentTime, &value.x);
    return value;
}

static CGRect interpolateRectInLayerKey(CALayer *layer, NSString *key,
                                        CFTimeInterval currentTime)
{
    CGRect value = [key isEqualToString: @"bounds"] ? layer.bounds : [[layer valueForKey: key] rectValue];
    if (!lbStill(layer))
        LBAnimatedNumbers(layer, [key UTF8String], LBRectangle, currentTime, &value.origin.x);
    return value;
}

