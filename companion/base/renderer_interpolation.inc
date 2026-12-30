static CGFloat applyMediaTimingFunction(CAMediaTimingFunction *function,
                                        CGFloat t)
{
    return [function _solveForInput: t];
}

static CGFloat mediaTimingScale(CAAnimation *animation,
                                CFTimeInterval currentTime)
{
    CFTimeInterval begin = [animation beginTime];
    CFTimeInterval duration = [animation duration];
    // beginTime is set by the first animation frame; a render before that
    // (e.g. from a view display) shows the start value. Clamp so a late render
    // can't extrapolate far past the end value.
    if (begin <= 0)
        return 0;
    if (duration <= 0)
        return 1;

    CFTimeInterval delta = currentTime - begin;
    if ([animation isKindOfClass: [CASpringAnimation class]])
        return [(CASpringAnimation *) animation
                _springProgressAtTime: MIN(MAX(delta, 0.0), duration)];

    double zeroToOne = MIN(MAX(delta / duration, 0.0), 1.0);
    CAMediaTimingFunction *function = [animation timingFunction];

    if (function == nil)
        function = [CAMediaTimingFunction
                functionWithName: kCAMediaTimingFunctionDefault];

    return applyMediaTimingFunction(function, zeroToOne);
}

// Copies the first `knots` key times into times when they are usable: every one a
// number in [0,1] and none smaller than the one before (a NaN is not a number in
// range). Anything else is ignored, as documented for CAKeyframeAnimation.keyTimes.
static BOOL copyUsableKeyTimes(NSArray *keyTimes, NSUInteger knots,
                               double *times)
{
    if ([keyTimes count] < knots || knots < 2)
        return NO;

    double previous = 0;
    for (NSUInteger i = 0; i < knots; i++) {
        double time = [[keyTimes objectAtIndex: i] doubleValue];
        if (!(time >= previous && time <= 1))
            return NO;
        times[i] = previous = time;
    }
    return YES;
}

// The index of the span of knot times that progress falls in: the last knot at or
// before progress starts the span, the first span when there is none, and there
// are `spans` spans.
static NSUInteger spanAtProgress(const double *times, NSUInteger spans,
                                 double progress)
{
    NSUInteger index = 0;

    while (index + 1 < spans && times[index + 1] <= progress)
        index++;
    return index;
}

enum { StackKnots = 32 };

// The two values a keyframe animation is between at the given time and how far
// through that span it is. Linear, discrete and (for values with a distance)
// paced modes are covered. NO, so that the caller leaves the layer at its model
// value, for what is not: a path (the docs say values are then ignored), cubic
// modes, fewer than two values (an animation of one value shows nothing), and a
// paced animation of values without a distance.
//
// QUIRK: the documentation says little about key times that do not fit the values.
// Black-box observation of macOS 26.7.3 (tier 2): the key times are used as long as
// there are at least two numbers in [0,1] that never decrease, whatever the first and
// last are: before the first key time the first value is shown and after the last
// one the last value; with more key times than values, or fewer, only as many of the
// leading ones as there are knots are used (fewer than values: only the leading values
// take part); with no usable key times the knots are evenly spaced. A discrete
// animation takes one more key time than values, or just as many, in which case the
// last value is not reached before the end of the animation: the value of a span holds
// from its key time until the next.
// Test: the key time checks of tests/quartzcore-keyframe-animation-render.m
//
// GUESS: a paced animation ignores timingFunctions (the header says it ignores
// keyTimes and timingFunctions) but still gets the animation's own timingFunction.
static BOOL keyframeSpan(CAKeyframeAnimation *animation,
                         CFTimeInterval currentTime,
                         double (*distance)(id, id), id *from, id *to,
                         double *fraction)
{
    if ([animation path] != NULL)
        return NO;

    NSArray *values = [animation values];
    NSUInteger count = [values count];
    NSString *mode = [animation calculationMode];
    BOOL discrete = [mode isEqualToString: kCAAnimationDiscrete];
    BOOL paced = [mode isEqualToString: kCAAnimationPaced];

    if (count < 2 || (!discrete && !paced &&
                      ![mode isEqualToString: kCAAnimationLinear]))
        return NO;
    if (paced && distance == NULL)
        return NO;

    CFTimeInterval begin = [animation beginTime];
    CFTimeInterval duration = [animation duration];
    double progress = 0;
    // As for the basic animations, nothing has started before beginTime is set.
    if (begin > 0)
        progress = duration > 0
                ? MIN(MAX((currentTime - begin) / duration, 0.0), 1.0)
                : 1;
    // The animation's own timing function comes first, then the one of the span.
    if ([animation timingFunction] != nil)
        progress = applyMediaTimingFunction([animation timingFunction],
                                            progress);

    // Linear and paced animations have a knot per value, a discrete one a knot at the
    // start of every value and one at the end of the last.
    NSUInteger knots = discrete ? count + 1 : count;
    double stackTimes[StackKnots];
    double *times = knots <= StackKnots ? stackTimes
                                        : malloc(knots * sizeof(double));

    if (times == NULL)
        return NO;

    if (paced) {
        double total = 0;
        times[0] = 0;
        for (NSUInteger i = 1; i < count; i++) {
            total += distance([values objectAtIndex: i - 1],
                              [values objectAtIndex: i]);
            times[i] = total;
        }
        for (NSUInteger i = 1; i < count; i++)
            times[i] = total > 0 ? times[i] / total : (double) i / (count - 1);
    } else {
        NSArray *keyTimes = [animation keyTimes];
        NSUInteger given = [keyTimes count];
        NSUInteger used = MIN(given, knots);

        if (copyUsableKeyTimes(keyTimes, used, times)) {
            knots = used;
        } else {
            for (NSUInteger i = 0; i < knots; i++)
                times[i] = (double) i / (knots - 1);
        }
    }

    if (discrete) {
        // the value of a span holds from its key time until the next
        *from = *to = [values objectAtIndex: spanAtProgress(times, knots - 1, progress)];
        *fraction = 0;
    } else if (progress <= times[0]) {
        *from = *to = [values objectAtIndex: 0];
        *fraction = 0;
    } else if (progress >= times[knots - 1]) {
        *from = *to = [values objectAtIndex: knots - 1];
        *fraction = 0;
    } else {
        NSUInteger index = spanAtProgress(times, knots - 1, progress);
        double start = times[index], end = times[index + 1];
        double local = end > start ? (progress - start) / (end - start) : 1;
        NSArray *functions = paced ? nil : [animation timingFunctions];

        if (index < [functions count])
            local = applyMediaTimingFunction([functions objectAtIndex: index],
                                             local);
        *from = [values objectAtIndex: index];
        *to = [values objectAtIndex: index + 1];
        *fraction = local;
    }
    if (times != stackTimes)
        free(times);
    return YES;
}

static double floatDistance(id a, id b) {
    return fabs([b floatValue] - [a floatValue]);
}

static double pointDistance(id a, id b) {
    CGPoint pa = [a pointValue], pb = [b pointValue];
    return hypot(pb.x - pa.x, pb.y - pa.y);
}

// LogicBridge: a layer without animations has its model values on screen; they are read through the properties,
// not key-value coding, which boxes every value (this runs for each layer of each frame).
static inline BOOL lbStill(CALayer *layer) {
    return ![layer _lbHasAnimations];
}

static CGFloat interpolateFloatInLayerKey(CALayer *layer, NSString *key,
                                          CFTimeInterval currentTime)
{
    if (lbStill(layer) && [key isEqualToString: @"opacity"])
        return layer.opacity;
    CAAnimation *animation = [layer animationForKey: key];

    if (animation == nil)
        return [[layer valueForKey: key] floatValue];

    if ([animation isKindOfClass: [CABasicAnimation class]]) {
        CABasicAnimation *basic = (CABasicAnimation *) animation;

        id fromValue = [basic fromValue];
        id toValue = [basic toValue];

        if (toValue == nil)
            toValue = [layer valueForKey: key];

        CGFloat fromFloat = [fromValue floatValue];
        CGFloat toFloat = [toValue floatValue];

        CGFloat resultFloat;
        double timingScale = mediaTimingScale(animation, currentTime);

        resultFloat = fromFloat + (toFloat - fromFloat) * timingScale;

        return resultFloat;
    }

    if ([animation isKindOfClass: [CAKeyframeAnimation class]]) {
        id from, to;
        double fraction;

        if (keyframeSpan((CAKeyframeAnimation *) animation, currentTime,
                         floatDistance, &from, &to, &fraction))
            return [from floatValue] +
                   ([to floatValue] - [from floatValue]) * fraction;
        // a keyframe animation this renderer does not interpolate
        return [[layer valueForKey: key] floatValue];
    }

    return 0;
}

static CGPoint interpolatePointInLayerKey(CALayer *layer, NSString *key,
                                          CFTimeInterval currentTime)
{
    if (lbStill(layer)) {
        if ([key isEqualToString: @"position"])
            return layer.position;
        if ([key isEqualToString: @"anchorPoint"])
            return layer.anchorPoint;
    }
    CAAnimation *animation = [layer animationForKey: key];

    if (animation == nil)
        return [[layer valueForKey: key] pointValue];

    if ([animation isKindOfClass: [CABasicAnimation class]]) {
        CABasicAnimation *basic = (CABasicAnimation *) animation;

        id fromValue = [basic fromValue];
        id toValue = [basic toValue];

        if (toValue == nil)
            toValue = [layer valueForKey: key];

        CGPoint fromPoint = [fromValue pointValue];
        CGPoint toPoint = [toValue pointValue];

        CGPoint resultPoint;
        double timingScale = mediaTimingScale(animation, currentTime);

        resultPoint.x = fromPoint.x + (toPoint.x - fromPoint.x) * timingScale;
        resultPoint.y = fromPoint.y + (toPoint.y - fromPoint.y) * timingScale;

        return resultPoint;
    }

    if ([animation isKindOfClass: [CAKeyframeAnimation class]]) {
        id from, to;
        double fraction;

        if (keyframeSpan((CAKeyframeAnimation *) animation, currentTime,
                         pointDistance, &from, &to, &fraction)) {
            CGPoint a = [from pointValue], b = [to pointValue];
            return CGPointMake(a.x + (b.x - a.x) * fraction,
                               a.y + (b.y - a.y) * fraction);
        }
        // a keyframe animation this renderer does not interpolate
        return [[layer valueForKey: key] pointValue];
    }

    return CGPointMake(0, 0);
}

static CGRect interpolateRectInLayerKey(CALayer *layer, NSString *key,
                                        CFTimeInterval currentTime)
{
    if (lbStill(layer) && [key isEqualToString: @"bounds"])
        return layer.bounds;
    CAAnimation *animation = [layer animationForKey: key];

    if (animation == nil) {
        return [[layer valueForKey: key] rectValue];
    }

    if ([animation isKindOfClass: [CABasicAnimation class]]) {
        CABasicAnimation *basic = (CABasicAnimation *) animation;

        id fromValue = [basic fromValue];
        id toValue = [basic toValue];

        if (toValue == nil)
            toValue = [layer valueForKey: key];

        CGRect fromRect = [fromValue rectValue];
        CGRect toRect = [toValue rectValue];

        double timingScale = mediaTimingScale(animation, currentTime);

        CGRect resultRect;

        resultRect.origin.x =
                fromRect.origin.x +
                (toRect.origin.x - fromRect.origin.x) * timingScale;
        resultRect.origin.y =
                fromRect.origin.y +
                (toRect.origin.y - fromRect.origin.y) * timingScale;
        resultRect.size.width =
                fromRect.size.width +
                (toRect.size.width - fromRect.size.width) * timingScale;
        resultRect.size.height =
                fromRect.size.height +
                (toRect.size.height - fromRect.size.height) * timingScale;

        return resultRect;
    }

    if ([animation isKindOfClass: [CAKeyframeAnimation class]]) {
        id from, to;
        double fraction;

        if (keyframeSpan((CAKeyframeAnimation *) animation, currentTime, NULL,
                         &from, &to, &fraction)) {
            CGRect a = [from rectValue], b = [to rectValue];
            return CGRectMake(a.origin.x + (b.origin.x - a.origin.x) * fraction,
                              a.origin.y + (b.origin.y - a.origin.y) * fraction,
                              a.size.width + (b.size.width - a.size.width) * fraction,
                              a.size.height + (b.size.height - a.size.height) * fraction);
        }
        // a keyframe animation this renderer does not interpolate
        return [[layer valueForKey: key] rectValue];
    }

    return CGRectMake(0, 0, 0, 0);
}

