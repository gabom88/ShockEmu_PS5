#include <ApplicationServices/ApplicationServices.h>
#include <unistd.h>
#include <stdio.h>
#include <sys/time.h>
static void say(const char*s){struct timeval t;gettimeofday(&t,0);struct tm*m=localtime(&t.tv_sec);printf("%02d:%02d:%02d.%03d %s\n",m->tm_hour,m->tm_min,m->tm_sec,(int)t.tv_usec/1000,s);}
static void key(int k,int d,CGEventFlags f){CGEventRef e=CGEventCreateKeyboardEvent(0,k,d);CGEventSetFlags(e,f);CGEventPost(kCGHIDEventTap,e);usleep(60000);}
static CGPoint pos(void){CGEventRef e=CGEventCreate(0);return CGEventGetLocation(e);}
static void m(CGEventType t,int b,int dx,int dy){CGEventRef e=CGEventCreateMouseEvent(0,t,pos(),b);CGEventSetIntegerValueField(e,kCGMouseEventDeltaX,dx);CGEventSetIntegerValueField(e,kCGMouseEventDeltaY,dy);CGEventPost(kCGHIDEventTap,e);}
static void mv(CGEventType t,int dx,int dy){for(int i=0;i<40;i++){m(t,0,dx,dy);usleep(8000);}usleep(200000);}
int main(){printf("permiso %d\n",CGPreflightPostEventAccess());
say("mover sin capturar");mv(kCGEventMouseMoved,8,0);
say("Option+M");key(58,1,kCGEventFlagMaskAlternate|0x20);key(46,1,kCGEventFlagMaskAlternate|0x20);key(46,0,kCGEventFlagMaskAlternate|0x20);key(58,0,0);usleep(300000);
printf("cursor %.0f %.0f\n",pos().x,pos().y);
say("mover derecha");mv(kCGEventMouseMoved,8,0);
say("mover arriba");mv(kCGEventMouseMoved,0,-8);
say("clic izq + arrastrar");m(kCGEventLeftMouseDown,0,0,0);usleep(200000);mv(kCGEventLeftMouseDragged,-8,0);m(kCGEventLeftMouseUp,0,0,0);usleep(200000);
say("clic der");m(kCGEventRightMouseDown,1,0,0);usleep(200000);m(kCGEventRightMouseUp,1,0,0);usleep(200000);
say("W y Cmd");key(13,1,0);usleep(200000);key(55,1,kCGEventFlagMaskCommand|8);usleep(200000);key(55,0,0);key(13,0,0);
say("clic liberado");m(kCGEventLeftMouseDown,0,0,0);usleep(100000);m(kCGEventLeftMouseUp,0,0,0);say("fin");}
