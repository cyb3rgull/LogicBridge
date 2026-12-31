// What an animated layer shows right now (animation_values.m). The caller gives the layer's own value.
enum { LBNumber = 1, LBPair = 2, LBRectangle = 4, LBTransform = 16 }; // (how many numbers it has)
__attribute__((visibility("hidden"))) extern BOOL LBAnimatedNumbers(CALayer *layer, const char *key, int kind, double now, double *v); // YES: an animation acts on it
__attribute__((visibility("hidden"))) extern CGColorRef LBAnimatedColor(CALayer *layer, const char *key, double now, CGColorRef own);
__attribute__((visibility("hidden"))) extern id LBAnimatedObject(CALayer *layer, const char *key, double now, id own);
