// QuickJS-ng 0.18.0 (MIT, see LICENSE.quickjs) in one unit, with what the interface beside it has to know of the inside.
#include "quickjs.c"
int LBQuickJSReferences(JSValueConst v) { return JS_VALUE_HAS_REF_COUNT(v) ? JS_REF_COUNT(JS_VALUE_GET_PTR(v)) : 0; }
