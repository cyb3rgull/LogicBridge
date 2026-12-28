// CGSWin32 and Win32Window are built into the existing Cocotron frameworks.
// Extend their original event chain in the same AppKit compatibility library.
// The host keeps global coordinates in connection units. Device coordinates
// and actual raster sizes always follow the individual window.
#include <math.h>
typedef struct {
    uint32_t type,window;
    double widthPx,heightPx,sx,sy;
    uint32_t button,clicks,keycode,repeat;
    uint64_t flags;
    double scale,generation;
} LBDpiFramePrefix;
typedef struct {
    int kind;
    LBRect rect;
    unsigned char resized;
    double oldScale;
} LBDpiEvent;
enum { LBHostFrame=11, LBBackingChanged=8 };
static unsigned (*lbDisplays)(unsigned,double *);
static double (*lbWindowScale)(uint64_t);
static IMP lbScreens,lbBacking,lbDeviceSize,lbDeviceRect,lbFrameEvent,lbTopEvent;
static char lbBackingKey;
static unsigned lbDisplayGeneration;
#define DPI_CALL(T,...) ((T(*)(id,SEL,##__VA_ARGS__))objc_msgSend)
#define DPI_SEL(s) sel_registerName(s)
static id LBDpiNumber(double n) {
    return DPI_CALL(id,double)((id)objc_getClass("NSNumber"),DPI_SEL("numberWithDouble:"),n);
}
static id LBDpiArray(id item) {
    return DPI_CALL(id,id)((id)objc_getClass("NSArray"),DPI_SEL("arrayWithObject:"),item);
}
static id LBDpiScreens(id self,SEL cmd) {
    id fallback=((id(*)(id,SEL))lbScreens)(self,cmd);
    if (!LBInteger(fallback,"count")) return fallback;
    id first=LBAt(fallback,0);
    id result=LBSend((id)objc_getClass("NSMutableArray"),"array");
    unsigned count=lbDisplays(0,NULL);
    for (unsigned i=0;i<count;i++) {
        double d[8]={0};
        if (i>=lbDisplays(i,d) || !(d[4]>0)) break;
        id screen=LBSend(LBSend((id)objc_getClass("CGSScreen"),"new"),"autorelease");
        LBRect bounds={{d[0],d[1]},{d[2],d[3]}};
        DPI_CALL(void,unsigned)(screen,DPI_SEL("setDisplayID:"),i+1);
        DPI_CALL(void,LBRect)(screen,DPI_SEL("setBounds:"),bounds);
        DPI_CALL(void,LBRect)(screen,DPI_SEL("setNativeFrame:"),bounds);
        DPI_CALL(void,signed char)(screen,DPI_SEL("setHasNativeFrame:"),1);
        DPI_CALL(void,double)(screen,DPI_SEL("setBackingScale:"),d[4]);
        DPI_CALL(void,id)(screen,DPI_SEL("setName:"),LBSend(first,"name"));
        id mode=LBSend(LBSend(LBAt(LBSend(first,"modes"),0),"mutableCopy"),"autorelease");
        const char *names[]={"Width","Height","PixelWidth","PixelHeight"};
        double values[]={round(d[2]),round(d[3]),d[5],d[6]};
        for (int j=0;j<4;j++) DPI_CALL(void,id,id)(mode,DPI_SEL("setObject:forKey:"),LBDpiNumber(values[j]),LBColorString(names[j]));
        DPI_CALL(void,id)(screen,DPI_SEL("setModes:"),LBDpiArray(mode));
        DPI_CALL(void,id)(result,DPI_SEL("addObject:"),screen);
        lbDisplayGeneration=(unsigned)d[7];
    }
    return LBInteger(result,"count") ? result : fallback;
}
static double LBDpiScale(id self,SEL cmd) {
    id saved=objc_getAssociatedObject(self,&lbBackingKey);
    if (saved) return DPI_CALL(double)(saved,DPI_SEL("doubleValue"));
    uint64_t handle=(uint64_t)LBInteger(self,"nativeWindow");
    if (!handle) return ((double(*)(id,SEL))lbBacking)(self,cmd);
    double s=lbWindowScale(handle);
    objc_setAssociatedObject(self,&lbBackingKey,LBDpiNumber(s),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return s;
}
static LBSize LBDpiSize(id self,SEL cmd,LBSize size) {
    double s=LBDpiScale(self,DPI_SEL("toplevelBackingScaleFactor"));
    return (LBSize){fmax(1,round(size.width*s)),fmax(1,round(size.height*s))};
}
static LBRect LBDpiRect(id self,SEL cmd,LBRect r) {
    double s=LBDpiScale(self,DPI_SEL("toplevelBackingScaleFactor"));
    return (LBRect){{r.origin.x*s,r.origin.y*s},{r.size.width*s,r.size.height*s}};
}
static void LBDpiFrame(id self,SEL cmd,const LBDpiFramePrefix *frame) {
    void (*forward)(id,SEL,const void*)=(void*)lbFrameEvent;
    if (frame->type!=LBHostFrame || frame->scale<=0 || frame->widthPx<=0 || frame->heightPx<=0) {
        forward(self,cmd,frame);
        return;
    }
    double old=LBDpiScale(self,DPI_SEL("toplevelBackingScaleFactor"));
    if (old!=frame->scale)
        objc_setAssociatedObject(self,&lbBackingKey,LBDpiNumber(frame->scale),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ((unsigned)frame->generation>lbDisplayGeneration) {
        Ivar connection=class_getInstanceVariable(object_getClass(self),"_connection");
        if (connection) DPI_CALL(void)(object_getIvar(self,connection),DPI_SEL("displayLayoutChanged"));
    }
    forward(self,cmd,frame);
    if (old==frame->scale) return;
    LBDpiEvent change={.kind=LBBackingChanged,.oldScale=old};
    DPI_CALL(void,const LBDpiEvent*)(self,DPI_SEL("postToplevelEvent:"),&change);
}
static void LBDpiTopEvent(id self,SEL cmd,const LBDpiEvent *event) {
    if (event->kind!=LBBackingChanged) {
        ((void(*)(id,SEL,const void*))lbTopEvent)(self,cmd,event);
        return;
    }
    id window=LBSend(self,"delegate");
    LBSize size=LBFrame(self).size;
    DPI_CALL(void,LBSize,signed char)(self,DPI_SEL("invalidateContextWithNewSize:forceRebuild:"),size,1);
    DPI_CALL(void,id,double)(window,DPI_SEL("platformWindow:didChangeBackingScaleFrom:"),self,event->oldScale);
    DPI_CALL(void,signed char)(LBSend(window,"contentView"),DPI_SEL("setNeedsDisplay:"),1);
    DPI_CALL(void,signed char)(window,DPI_SEL("setViewsNeedDisplay:"),1);
}
// The installed NSView patch updates contentsScale on lockFocus. That is
// too late for inactive or cached layers. Update only AppKit-owned bitmaps
// before the callbacks, then let the existing tree traversal notify children.
static IMP lbBackingProperties;
static void LBDpiViewChanged(id view,SEL cmd) {
    if (DPI_CALL(signed char)(view,DPI_SEL("_viewDrawingBecomesLayerContents"))) {
        id layer=LBSend(view,"layer");
        double s=DPI_CALL(double)(LBSend(view,"window"),DPI_SEL("backingScaleFactor"));
        if (s>0 && DPI_CALL(double)(layer,DPI_SEL("contentsScale"))!=s) {
            DPI_CALL(void,double)(layer,DPI_SEL("setContentsScale:"),s);
            DPI_CALL(void,signed char)(view,DPI_SEL("setNeedsDisplay:"),1);
        }
    }
    ((void(*)(id,SEL))lbBackingProperties)(view,cmd);
}
// NSView aligned its base rectangle in whole points. Let NSWindow align
// in device pixels, preserving fractional view origins and bounds transforms.
static IMP lbAlignedRect;
static LBRect LBDpiAlignedRect(id self,SEL cmd,LBRect rect,unsigned long options) {
    id window=LBSend(self,"window");
    if (!window) return ((LBRect(*)(id,SEL,LBRect,unsigned long))lbAlignedRect)(self,cmd,rect,options);
    LBRect base,aligned,result;
    typedef void (*Convert)(LBRect*,id,SEL,LBRect,id);
    ((Convert)objc_msgSend_stret)(&base,self,DPI_SEL("convertRect:toView:"),rect,nil);
    if ((signed char)LBInteger(self,"isFlipped")) {
        // Swap only the MinY and MaxY options in each option group.
        const unsigned long minY=2ul | (2ul<<8) | (2ul<<16);
        const unsigned long maxY=minY<<2;
        options=(options & ~(minY|maxY)) | ((options&minY)<<2) | ((options&maxY)>>2);
    }
    ((void(*)(LBRect*,id,SEL,LBRect,unsigned long))objc_msgSend_stret)(&aligned,window,cmd,base,options);
    ((Convert)objc_msgSend_stret)(&result,self,DPI_SEL("convertRect:fromView:"),aligned,nil);
    return result;
}
// NSDisplay's legacy content-area query used display zero for the desktop.
// CGS positions are y-down, AppKit positions y-up relative to the primary.
static IMP lbVisibleFrame;
static void (*lbContentArea)(unsigned,double*);
static double (*lbScreenUnit)(unsigned);
static LBRect LBDpiVisibleFrame(id screen,SEL cmd) {
    unsigned display=DPI_CALL(unsigned)(screen,DPI_SEL("cgDirectDisplayID"));
    double primary[8]={0},area[4]={0};
    if (display && display<=lbDisplays(0,primary)) {
        double unit=lbScreenUnit(0);
        lbContentArea(display-1,area);
        if (unit>0 && area[2]>0 && area[3]>0) {
            LBRect frame=LBFrame(screen);
            double x=area[0]/unit,y=primary[3]-(area[1]+area[3])/unit;
            double right=fmin(frame.origin.x+frame.size.width,x+area[2]/unit);
            double top=fmin(frame.origin.y+frame.size.height,y+area[3]/unit);
            x=fmax(x,frame.origin.x);
            y=fmax(y,frame.origin.y);
            if (right>x && top>y) return (LBRect){{x,y},{right-x,top-y}};
        }
    }
    return ((LBRect(*)(id,SEL))lbVisibleFrame)(screen,cmd);
}
static void LBInstallDpi(void) {
    Class cg=objc_getClass("CGSWindowWin32"), platform=objc_getClass("Win32Window");
    Class connection=objc_getClass("CGSConnectionWin32");
    if (!cg || !platform || !connection || lbBacking) return;
    lbDisplays=dlsym(RTLD_DEFAULT,"lbws_dpi_display");
    lbWindowScale=dlsym(RTLD_DEFAULT,"lbws_window_scale");
    if (!lbDisplays || !lbWindowScale) return;
    lbContentArea=dlsym(RTLD_DEFAULT,"lbws_screen_content_area");
    lbScreenUnit=dlsym(RTLD_DEFAULT,"lbws_screen_scale");
    Class screen=objc_getClass("NSScreen");
    if (lbContentArea && lbScreenUnit && !getenv("LB_INWINDOW_MENU") &&
        screen && class_getInstanceMethod(screen,DPI_SEL("cgDirectDisplayID")))
        LBHook(screen,"visibleFrame",(IMP)LBDpiVisibleFrame,&lbVisibleFrame);
    LBHook(cg,"toplevelBackingScaleFactor",(IMP)LBDpiScale,&lbBacking);
    LBHook(cg,"toplevelDeviceSizeForSize:",(IMP)LBDpiSize,&lbDeviceSize);
    LBHook(cg,"toplevelDeviceRectForRect:",(IMP)LBDpiRect,&lbDeviceRect);
    LBHook(cg,"hostEvent:",(IMP)LBDpiFrame,&lbFrameEvent);
    LBHook(platform,"toplevelEvent:",(IMP)LBDpiTopEvent,&lbTopEvent);
    LBHook(connection,"buildScreens",(IMP)LBDpiScreens,&lbScreens);
    Class view=objc_getClass("NSView");
    if (class_getInstanceMethod(objc_getClass("NSWindow"),DPI_SEL("backingAlignedRect:options:")))
        LBHook(view,"backingAlignedRect:options:",(IMP)LBDpiAlignedRect,&lbAlignedRect);
    if (view && class_getInstanceMethod(view,DPI_SEL("_viewDrawingBecomesLayerContents")))
        LBHook(view,"_backingPropertiesDidChange",(IMP)LBDpiViewChanged,&lbBackingProperties);
    unsigned count=lbDisplays(0,NULL);
    if (getenv("LB_TRACE_DPI")) fprintf(stderr,"LB_DPI screens=%u\n",count);
}
#undef DPI_SEL
#undef DPI_CALL
