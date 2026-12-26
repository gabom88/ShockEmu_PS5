#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <os/log.h>
#define T(fmt,...) os_log(OS_LOG_DEFAULT,"[Prueba] " fmt,##__VA_ARGS__)
static void (*build)(uint8_t*); static uint8_t r[64]; static CGEventSourceRef src;
static void post(CGEventRef c){ [NSApp postEvent:[NSEvent eventWithCGEvent:c] atStart:NO]; }
static void key(int k,bool d,CGEventFlags f){ CGEventRef c=CGEventCreateKeyboardEvent(src,k,d); CGEventSetFlags(c,f); post(c);}
static void flags(int k,CGEventFlags f){ CGEventRef c=CGEventCreateKeyboardEvent(src,k,true); CGEventSetType(c,kCGEventFlagsChanged); CGEventSetFlags(c,f); post(c);}
static void mouse(CGEventType t,int b,int dx,int dy){ CGEventRef c=CGEventCreateMouseEvent(src,t,CGPointMake(500,400),b); CGEventSetIntegerValueField(c,kCGMouseEventDeltaX,dx); CGEventSetIntegerValueField(c,kCGMouseEventDeltaY,dy); post(c);}
static NSMutableArray *steps;
static void step(const char*n,void(^a)(void),bool(^ok)(void)){ [steps addObject:@[@(n),[a copy],[ok copy]]]; }
static void next(void){
  if(!steps.count){T("FIN");return;}
  NSArray*s=[[steps[0] retain] autorelease]; [steps removeObjectAtIndex:0]; [s retain];
  ((void(^)(void))s[1])();
  dispatch_after(dispatch_time(0,70*NSEC_PER_MSEC),dispatch_get_main_queue(),^{ build(r);
    T("%{public}s %{public}@ | %02x %02x %02x %02x b=%02x %02x %02x t=%02x %02x",((bool(^)(void))s[2])()?"OK":"FALLO",s[0],r[1],r[2],r[3],r[4],r[5],r[6],r[7]&3,r[8],r[9]); next();});
}
__attribute__((constructor)) static void go(void){
 dispatch_after(dispatch_time(0,12*NSEC_PER_SEC),dispatch_get_main_queue(),^{
  build=dlsym(RTLD_DEFAULT,"shockemu_build_report"); steps=[NSMutableArray new]; src=CGEventSourceCreate(kCGEventSourceStatePrivate);
  Class c=NSClassFromString(@"_TtC10RemotePlay17RPWindowStreaming"); T("clase %{public}@ super %{public}@",c,[c superclass]);
  NSWindow*w=[[c alloc] initWithContentRect:NSMakeRect(200,200,800,500) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  [NSApp activateIgnoringOtherApps:YES]; [w makeKeyAndOrderFront:nil];
  dispatch_after(dispatch_time(0,2*NSEC_PER_SEC),dispatch_get_main_queue(),^{
   T("activa=%d ventana=%{public}@",NSApp.isActive,NSApp.keyWindow.className);
   step("reposo",^{},^{return (bool)(r[1]==0x80&&r[2]==0x80&&r[5]==8&&r[6]==0);});
   step("W stick arriba",^{key(13,1,0);},^{return (bool)(r[2]==1);});
   step("W+D diagonal",^{key(2,1,0);},^{return (bool)(r[1]>0xd0&&r[1]<0xe0&&r[2]<0x30);});
   step("soltar",^{key(13,0,0);key(2,0,0);},^{return (bool)(r[1]==0x80&&r[2]==0x80);});
   step("espacio X",^{key(49,1,0);},^{return (bool)(r[5]==0x28);});
   step("soltar X",^{key(49,0,0);},^{return (bool)(r[5]==8);});
   step("Shift O",^{flags(56,kCGEventFlagMaskShift|2);},^{return (bool)(r[5]==0x48);});
   step("soltar Shift",^{flags(56,0);},^{return (bool)(r[5]==8);});
   step("raton sin capturar",^{mouse(kCGEventMouseMoved,0,20,0);},^{return (bool)(r[3]==0x80);});
   step("Option+M captura",^{key(46,1,kCGEventFlagMaskAlternate);key(46,0,kCGEventFlagMaskAlternate);},^{return (bool)(r[3]==0x80&&r[5]==8);});
   step("clic izq R1",^{mouse(kCGEventLeftMouseDown,0,0,0);},^{return (bool)(r[6]==2);});
   step("arrastrar mueve camara",^{for(int i=0;i<30;i++)dispatch_after(dispatch_time(0,i*4*NSEC_PER_MSEC),dispatch_get_main_queue(),^{mouse(kCGEventLeftMouseDragged,0,10,0);});},^{return (bool)(r[3]>0xa0&&r[6]==2);});
   step("esperar",^{},^{return (bool)true;});
   step("camara para",^{mouse(kCGEventLeftMouseUp,0,0,0);},^{return (bool)(r[3]==0x80&&r[6]==0);});
   step("Cmd suelta todo",^{key(13,1,0);flags(55,kCGEventFlagMaskCommand|8);},^{return (bool)(r[2]==0x80);});
   step("raton liberado",^{flags(55,0);mouse(kCGEventLeftMouseDown,0,0,0);},^{return (bool)(r[6]==0);});
   next(); }); }); }
