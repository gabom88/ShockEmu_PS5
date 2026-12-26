// ShockEmu: presents a virtual DualShock 4 to PS Remote Play, driven by keyboard and mouse.
//
// It replaces the IOHID calls Remote Play uses to talk to a controller and feeds it DualShock 4
// USB input reports. The key mapping arrives in SHOCKEMU_CONFIG, written by shockemu.py.

#import <AppKit/AppKit.h>
#include <IOKit/hid/IOHIDLib.h>
#include <math.h>
#include <os/log.h>
#include <pthread.h>
#include <time.h>

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "[ShockEmu] " fmt, ##__VA_ARGS__)

static const uint64_t kTickNs = 8000000;     // 125 reports per second
static const uint64_t kMinPressNs = 45000000; // Quick taps still last a few video frames
enum { kLookTicks = 6 };                      // Mouse speed is averaged over 48 ms

// ---------------------------------------------------------------------------------------------
// Mapping
// ---------------------------------------------------------------------------------------------

// Order must match OUTPUTS in shockemu.py
enum {
	OUT_DPAD_UP, OUT_DPAD_LEFT, OUT_DPAD_RIGHT, OUT_DPAD_DOWN,
	OUT_X, OUT_O, OUT_SQUARE, OUT_TRIANGLE, OUT_PS, OUT_TOUCHPAD, OUT_OPTIONS, OUT_SHARE,
	OUT_L1, OUT_L2, OUT_L3, OUT_R1, OUT_R2, OUT_R3,
	OUT_LX_NEG, OUT_LX_POS, OUT_LY_NEG, OUT_LY_POS, OUT_RX_NEG, OUT_RX_POS, OUT_RY_NEG, OUT_RY_POS,
	OUT_COUNT
};

// Inputs 0-255 are macOS key codes; the mouse follows. Must match MOUSE in shockemu.py
enum { IN_MOUSE = 256, IN_WHEEL_UP = IN_MOUSE + 5, IN_WHEEL_DOWN, IN_COUNT };

static uint32_t gMap[IN_COUNT]; // Bit mask of outputs for each input

static struct {
	bool enabled, leftStick;
	float sensX, sensY, deadZone, curve, smoothing;
} gLook;

static void loadConfig(void) {
	NSString *config = NSProcessInfo.processInfo.environment[@"SHOCKEMU_CONFIG"];
	for (NSString *entry in [config componentsSeparatedByString:@";"]) {
		NSArray<NSString *> *f = [entry componentsSeparatedByString:@","];
		if (f.count == 3 && [f[0] isEqual:@"map"]) {
			int in = f[1].intValue, out = f[2].intValue;
			if (in >= 0 && in < IN_COUNT && out >= 0 && out < OUT_COUNT) gMap[in] |= 1u << out;
		} else if (f.count == 7 && [f[0] isEqual:@"look"]) {
			gLook.enabled = true;
			gLook.leftStick = f[1].intValue != 0;
			gLook.sensX = f[2].floatValue;
			gLook.sensY = f[3].floatValue;
			gLook.deadZone = f[4].floatValue;
			gLook.curve = f[5].floatValue;
			gLook.smoothing = f[6].floatValue;
		}
	}
	if (!config.length) LOG("No mapping received; start Remote Play with shockemu.py");
}

// ---------------------------------------------------------------------------------------------
// Input state: written by the main thread, read by whichever thread Remote Play polls HID on
// ---------------------------------------------------------------------------------------------

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static bool gDown[IN_COUNT];
static uint64_t gPressedUntil[IN_COUNT];
static bool gCaptured;
static float gMoveX, gMoveY;            // Mouse movement since the last tick
static struct { float x, y; } gHistory[kLookTicks]; // Movement in each of the last ticks
static int gHistoryAt, gMovingTicks;
static float gStickX, gStickY;

static uint64_t nowNs(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static void setInput(int in, bool down) {
	if (in < 0 || in >= IN_COUNT) return;
	pthread_mutex_lock(&gLock);
	if (down && !gDown[in]) gPressedUntil[in] = nowNs() + kMinPressNs;
	gDown[in] = down;
	pthread_mutex_unlock(&gLock);
}

static void resetMouseLocked(void) {
	gMoveX = gMoveY = gStickX = gStickY = 0;
	memset(gHistory, 0, sizeof gHistory);
	gMovingTicks = 0;
}

static void releaseAll(void) {
	pthread_mutex_lock(&gLock);
	memset(gDown, 0, sizeof gDown);
	memset(gPressedUntil, 0, sizeof gPressedUntil);
	resetMouseLocked();
	pthread_mutex_unlock(&gLock);
}

// Mouse speed -> stick position. Movement arrives unevenly, often in batches up to about 30 ms
// apart, so the speed is averaged over the last few ticks. No movement is lost or counted twice.
static void updateLookLocked(void) {
	gHistory[gHistoryAt] = (typeof(*gHistory)){gMoveX, gMoveY};
	gHistoryAt = (gHistoryAt + 1) % kLookTicks;
	gMoveX = gMoveY = 0;
	float dx = 0, dy = 0;
	for (int i = 0; i < kLookTicks; i++) { dx += gHistory[i].x; dy += gHistory[i].y; }
	if (dx == 0 && dy == 0) {
		gStickX = gStickY = 0;
		gMovingTicks = 0;
		return;
	}
	// When movement starts, average only over the time it has lasted so the camera reacts at once
	if (gMovingTicks < kLookTicks) gMovingTicks++;
	int ticks = MAX(2, gMovingTicks);
	dx /= ticks;
	dy /= ticks;
	// At sensitivity 1, about 20 points per tick push the stick all the way
	float vx = dx * gLook.sensX / 20, vy = dy * gLook.sensY / 20;
	float mag = hypotf(vx, vy);
	if (mag < 1e-4f) { gStickX = gStickY = 0; return; }
	// Start just past the game's own dead zone so that small movements register
	float out = gLook.deadZone + (1 - gLook.deadZone) * powf(MIN(mag, 1), gLook.curve);
	gStickX = gStickX * gLook.smoothing + vx / mag * out * (1 - gLook.smoothing);
	gStickY = gStickY * gLook.smoothing + vy / mag * out * (1 - gLook.smoothing);
}

// ---------------------------------------------------------------------------------------------
// DualShock 4 USB input report
// ---------------------------------------------------------------------------------------------

typedef struct __attribute__((packed)) {
	uint8_t id, leftX, leftY, rightX, rightY, buttons1, buttons2, buttons3, l2, r2;
	uint16_t timestamp;
} DS4Report;

static const uint8_t kIdleReport[64] = {
	0x01, 0x80, 0x80, 0x80, 0x80, 0x08, 0x00, 0x00, 0x00, 0x00, 0xc8, 0xad, 0xf9, 0x04, 0x00, 0xfe,
	0xff, 0xfc, 0xff, 0xe5, 0xfe, 0xcb, 0x1f, 0x69, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1b, 0x00,
	0x00, 0x01, 0x63, 0x8b, 0x80, 0xc1, 0x2e, 0x80, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00,
	0x80, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00,
};

static uint8_t axis(float v) { return (uint8_t)lrintf(128 + MAX(-1, MIN(1, v)) * 127); }

void shockemu_build_report(uint8_t report[64]) {
	static uint32_t counter;
	pthread_mutex_lock(&gLock);
	uint64_t now = nowNs();
	uint32_t on = 0;
	for (int i = 0; i < IN_COUNT; i++)
		if (gDown[i] || now < gPressedUntil[i]) on |= gMap[i];
	if (gLook.enabled && gCaptured) updateLookLocked();
	float mouseX = gStickX, mouseY = gStickY;
	pthread_mutex_unlock(&gLock);

#define ON(o) ((on >> (o)) & 1)
	float s[4] = {
		(float)ON(OUT_LX_POS) - ON(OUT_LX_NEG), (float)ON(OUT_LY_POS) - ON(OUT_LY_NEG),
		(float)ON(OUT_RX_POS) - ON(OUT_RX_NEG), (float)ON(OUT_RY_POS) - ON(OUT_RY_NEG),
	};
	for (int i = 0; i < 4; i += 2) { // Keep diagonals inside the stick's circle
		float mag = hypotf(s[i], s[i + 1]);
		if (mag > 1) { s[i] /= mag; s[i + 1] /= mag; }
	}
	float *look = gLook.leftStick ? s : s + 2;
	look[0] += mouseX;
	look[1] += mouseY;

	// Hat switch, indexed by [vertical + 1][horizontal + 1]; 8 is centered
	static const uint8_t hat[3][3] = {{7, 0, 1}, {6, 8, 2}, {5, 4, 3}};
	int v = (int)ON(OUT_DPAD_DOWN) - (int)ON(OUT_DPAD_UP), h = (int)ON(OUT_DPAD_RIGHT) - (int)ON(OUT_DPAD_LEFT);

	memcpy(report, kIdleReport, sizeof kIdleReport);
	DS4Report *r = (DS4Report *)report;
	r->leftX = axis(s[0]);
	r->leftY = axis(s[1]);
	r->rightX = axis(s[2]);
	r->rightY = axis(s[3]);
	r->buttons1 = hat[v + 1][h + 1] | ON(OUT_SQUARE) << 4 | ON(OUT_X) << 5 | ON(OUT_O) << 6 | ON(OUT_TRIANGLE) << 7;
	r->buttons2 = ON(OUT_L1) | ON(OUT_R1) << 1 | ON(OUT_L2) << 2 | ON(OUT_R2) << 3 |
	              ON(OUT_SHARE) << 4 | ON(OUT_OPTIONS) << 5 | ON(OUT_L3) << 6 | ON(OUT_R3) << 7;
	r->buttons3 = (uint8_t)(ON(OUT_PS) | ON(OUT_TOUCHPAD) << 1 | counter << 2);
	r->l2 = ON(OUT_L2) ? 255 : 0;
	r->r2 = ON(OUT_R2) ? 255 : 0;
	r->timestamp = (uint16_t)(counter * 1500); // Units of 16/3 microseconds
	counter++;
#undef ON
}

// ---------------------------------------------------------------------------------------------
// Keyboard and mouse
// ---------------------------------------------------------------------------------------------

static bool streamingWindowIsKey(void) {
	Class cls = NSClassFromString(@"_TtC10RemotePlay17RPWindowStreaming");
	return cls && NSApp.isActive && [NSApp.keyWindow isKindOfClass:cls];
}

static void setCaptured(bool on) {
	if (on == gCaptured) return;
	pthread_mutex_lock(&gLock);
	gCaptured = on;
	for (int i = IN_MOUSE; i < IN_COUNT; i++) { gDown[i] = false; gPressedUntil[i] = 0; }
	resetMouseLocked();
	pthread_mutex_unlock(&gLock);
	if (on) { // The hidden cursor stays put, so clicks must land on the game and not on a menu or another window
		NSRect f = NSApp.keyWindow.frame;
		CGWarpMouseCursorPosition(CGPointMake(NSMidX(f), NSMaxY(NSScreen.screens[0].frame) - NSMidY(f)));
	}
	CGAssociateMouseAndMouseCursorPosition(!on);
	if (on) [NSCursor hide]; else [NSCursor unhide];
	LOG("Mouse %{public}@", on ? @"captured" : @"released");
}

// Device-dependent flag of each modifier key, which tells left from right
static NSUInteger modifierMask(unsigned short key) {
	switch (key) {
		case 56: return 0x02; // Left shift
		case 60: return 0x04;
		case 59: return 0x01; // Left control
		case 62: return 0x2000;
		case 58: return 0x20; // Left option
		case 61: return 0x40;
		default: return 0;
	}
}

static NSEvent *handleEvent(NSEvent *e) {
	if (!streamingWindowIsKey()) return e;
	NSEventType type = e.type;

	if (type == NSEventTypeFlagsChanged) {
		if (e.modifierFlags & NSEventModifierFlagCommand) { // Cmd belongs to macOS
			releaseAll();
			setCaptured(false);
			return e;
		}
		NSUInteger mask = modifierMask(e.keyCode);
		if (mask) setInput(e.keyCode, (e.modifierFlags & mask) != 0);
		return e;
	}
	if (type == NSEventTypeKeyDown || type == NSEventTypeKeyUp) {
		unsigned short key = e.keyCode;
		bool down = type == NSEventTypeKeyDown;
		if (e.modifierFlags & NSEventModifierFlagCommand) return e;
		if (down && (key == 100 || (key == 46 && (e.modifierFlags & NSEventModifierFlagOption)))) { // F8, Option+M
			if (!e.isARepeat) setCaptured(!gCaptured);
			return nil;
		}
		if (!down || !e.isARepeat) setInput(key, down);
		return key < 256 && gMap[key] ? nil : e;
	}
	if (!gCaptured) return e;

	switch (type) {
		case NSEventTypeLeftMouseDown: setInput(IN_MOUSE, true); return nil;
		case NSEventTypeLeftMouseUp: setInput(IN_MOUSE, false); return nil;
		case NSEventTypeRightMouseDown: setInput(IN_MOUSE + 1, true); return nil;
		case NSEventTypeRightMouseUp: setInput(IN_MOUSE + 1, false); return nil;
		case NSEventTypeOtherMouseDown:
		case NSEventTypeOtherMouseUp:
			if (e.buttonNumber < 5) setInput(IN_MOUSE + (int)e.buttonNumber, type == NSEventTypeOtherMouseDown);
			return nil;
		case NSEventTypeScrollWheel:
			// Skip trackpad inertia. A press and release leaves a tap of kMinPressNs.
			if (e.momentumPhase == NSEventPhaseNone && fabs(e.scrollingDeltaY) > 0.1) {
				int in = e.scrollingDeltaY > 0 ? IN_WHEEL_UP : IN_WHEEL_DOWN;
				setInput(in, true);
				setInput(in, false);
			}
			return nil;
		case NSEventTypeMouseMoved:
		case NSEventTypeLeftMouseDragged:
		case NSEventTypeRightMouseDragged:
		case NSEventTypeOtherMouseDragged:
			pthread_mutex_lock(&gLock);
			gMoveX += e.deltaX;
			gMoveY += e.deltaY;
			pthread_mutex_unlock(&gLock);
			return nil;
		default: return e;
	}
}

__attribute__((constructor)) static void start(void) {
	if (![NSBundle.mainBundle.bundleIdentifier isEqual:@"com.playstation.RemotePlay"]) return;
	loadConfig();
	dispatch_async(dispatch_get_main_queue(), ^{
		NSEventMask mask = NSEventMaskKeyDown | NSEventMaskKeyUp | NSEventMaskFlagsChanged |
			NSEventMaskMouseMoved | NSEventMaskScrollWheel |
			NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged |
			NSEventMaskRightMouseDown | NSEventMaskRightMouseUp | NSEventMaskRightMouseDragged |
			NSEventMaskOtherMouseDown | NSEventMaskOtherMouseUp | NSEventMaskOtherMouseDragged;
		[NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^(NSEvent *e) { return handleEvent(e); }];
		void (^letGo)(NSNotification *) = ^(NSNotification *n) { releaseAll(); setCaptured(false); };
		[NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidResignActiveNotification
			object:nil queue:nil usingBlock:letGo];
		[NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResignKeyNotification
			object:nil queue:nil usingBlock:letGo];
		if (!NSClassFromString(@"_TtC10RemotePlay17RPWindowStreaming"))
			LOG("This Remote Play version has no known streaming window: keyboard and mouse will not work");
	});
	LOG("Loaded");
}

// ---------------------------------------------------------------------------------------------
// Virtual controller, seen by Remote Play through IOHID
// ---------------------------------------------------------------------------------------------

static IOHIDReportCallback gCallback;
static void *gContext;
static uint8_t *gReport;
static CFIndex gReportLength;
static CFRunLoopTimerRef gTimer;

// Remote Play may retain or hash these, so they must be real CF objects
static CFTypeRef fakeObject(CFTypeRef *slot) {
	if (!*slot) *slot = CFDataCreateMutable(NULL, 0);
	return *slot;
}
static CFTypeRef gManager, gDevice;
#define MANAGER ((IOHIDManagerRef)fakeObject(&gManager))
#define DEVICE ((IOHIDDeviceRef)fakeObject(&gDevice))

static void tick(CFRunLoopTimerRef timer, void *info) {
	if (!gCallback || !gReport || gReportLength < 64) return;
	shockemu_build_report(gReport);
	gCallback(gContext, kIOReturnSuccess, DEVICE, kIOHIDReportTypeInput, 1, gReport, 64);
}

static void schedule(CFRunLoopRef loop, CFStringRef mode) {
	if (!gTimer) gTimer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent(), kTickNs / 1e9, 0, 0, tick, NULL);
	CFRunLoopAddTimer(loop, gTimer, mode);
}

static IOHIDManagerRef my_ManagerCreate(CFAllocatorRef a, IOOptionBits o) {
	LOG("IOHIDManagerCreate");
	return (IOHIDManagerRef)CFRetain(MANAGER);
}
static IOReturn my_ManagerOpen(IOHIDManagerRef m, IOOptionBits o) { return kIOReturnSuccess; }
static IOReturn my_ManagerClose(IOHIDManagerRef m, IOOptionBits o) { return kIOReturnSuccess; }
static CFSetRef my_ManagerCopyDevices(IOHIDManagerRef m) {
	const void *devices[] = {DEVICE};
	return CFSetCreate(NULL, devices, 1, &kCFTypeSetCallBacks);
}
static void my_ManagerRegisterMatching(IOHIDManagerRef m, IOHIDDeviceCallback cb, void *ctx) { LOG("RegisterDeviceMatchingCallback"); }
static void my_ManagerRegisterRemoval(IOHIDManagerRef m, IOHIDDeviceCallback cb, void *ctx) {}
static void my_ManagerSetMatching(IOHIDManagerRef m, CFArrayRef multiple) {}
static void my_ManagerSchedule(IOHIDManagerRef m, CFRunLoopRef loop, CFStringRef mode) {
	LOG("IOHIDManagerScheduleWithRunLoop");
	schedule(loop, mode);
}
static void my_ManagerUnschedule(IOHIDManagerRef m, CFRunLoopRef loop, CFStringRef mode) {
	if (gTimer) CFRunLoopRemoveTimer(loop, gTimer, mode);
}
static IOReturn my_DeviceOpen(IOHIDDeviceRef d, IOOptionBits o) {
	LOG("IOHIDDeviceOpen");
	return kIOReturnSuccess;
}

static CFTypeRef my_DeviceGetProperty(IOHIDDeviceRef d, CFStringRef key) {
	static NSDictionary *properties;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		properties = [@{
			@kIOHIDVendorIDKey: @0x054c, @kIOHIDProductIDKey: @0x05c4, @kIOHIDVersionNumberKey: @0x0100,
			@kIOHIDTransportKey: @"USB", @kIOHIDManufacturerKey: @"Sony Computer Entertainment",
			@kIOHIDProductKey: @"Wireless Controller", @kIOHIDLocationIDKey: @0x14100000,
			@kIOHIDPrimaryUsagePageKey: @1, @kIOHIDPrimaryUsageKey: @5,
			@kIOHIDMaxInputReportSizeKey: @64, @kIOHIDMaxOutputReportSizeKey: @32, @kIOHIDMaxFeatureReportSizeKey: @64,
		} retain];
	});
	id value = properties[(NSString *)key];
	if (!value) LOG("Unknown property requested: %{public}@", (NSString *)key);
	return value;
}

static IOReturn my_DeviceGetReport(IOHIDDeviceRef d, IOHIDReportType type, CFIndex id, uint8_t *out, CFIndex *length) {
	static const uint8_t pairing[] = {0x12, 0x8B, 0x09, 0x07, 0x6D, 0x66, 0x1C, 0x08, 0x25, 0, 0, 0, 0, 0, 0, 0};
	static const uint8_t firmware[] = {0xA3, 0x41, 0x75, 0x67, 0x20, 0x20, 0x33, 0x20, 0x32, 0x30, 0x31, 0x33, 0, 0, 0, 0, 0, 0x30, 0x37, 0x3A, 0x30, 0x31, 0x3A, 0x31, 0x32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01, 0, 0x31, 0x03, 0, 0, 0, 0x49, 0, 0x05, 0, 0, 0x80, 0x03, 0};
	static const uint8_t calibration[] = {0x02, 0x01, 0, 0, 0, 0, 0, 0x87, 0x22, 0x7B, 0xDD, 0xB2, 0x22, 0x47, 0xDD, 0xBD, 0x22, 0x43, 0xDD, 0x1C, 0x02, 0x1C, 0x02, 0x7F, 0x1E, 0x2E, 0xDF, 0x60, 0x1F, 0x4C, 0xE0, 0x3A, 0x1D, 0xC6, 0xDE, 0x08, 0};
	const uint8_t *data;
	CFIndex size;
	switch (id) {
		case 0x12: data = pairing; size = sizeof pairing; break;
		case 0xa3: data = firmware; size = sizeof firmware; break;
		case 0x02: data = calibration; size = sizeof calibration; break;
		default:
			LOG("Unknown report requested: 0x%lx", (long)id);
			return kIOReturnUnsupported;
	}
	if (!out || !length || *length < size) return kIOReturnOverrun;
	memcpy(out, data, size);
	*length = size;
	return kIOReturnSuccess;
}

static IOReturn my_DeviceSetReport(IOHIDDeviceRef d, IOHIDReportType t, CFIndex id, const uint8_t *r, CFIndex n) {
	return kIOReturnSuccess; // Rumble and light bar have nowhere to go
}
static void my_DeviceRegisterInput(IOHIDDeviceRef d, uint8_t *report, CFIndex length, IOHIDReportCallback cb, void *ctx) {
	LOG("RegisterInputReportCallback (%ld bytes)", (long)length);
	gCallback = NULL;
	gReport = report;
	gReportLength = length;
	gContext = ctx;
	gCallback = cb;
}

#define INTERPOSE(mine, original) \
	__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *a, *b; } \
	interpose_##original = {(const void *)mine, (const void *)original};

INTERPOSE(my_ManagerCreate, IOHIDManagerCreate)
INTERPOSE(my_ManagerOpen, IOHIDManagerOpen)
INTERPOSE(my_ManagerClose, IOHIDManagerClose)
INTERPOSE(my_ManagerCopyDevices, IOHIDManagerCopyDevices)
INTERPOSE(my_ManagerRegisterMatching, IOHIDManagerRegisterDeviceMatchingCallback)
INTERPOSE(my_ManagerRegisterRemoval, IOHIDManagerRegisterDeviceRemovalCallback)
INTERPOSE(my_ManagerSetMatching, IOHIDManagerSetDeviceMatchingMultiple)
INTERPOSE(my_ManagerSchedule, IOHIDManagerScheduleWithRunLoop)
INTERPOSE(my_ManagerUnschedule, IOHIDManagerUnscheduleFromRunLoop)
INTERPOSE(my_DeviceOpen, IOHIDDeviceOpen)
INTERPOSE(my_DeviceGetProperty, IOHIDDeviceGetProperty)
INTERPOSE(my_DeviceGetReport, IOHIDDeviceGetReport)
INTERPOSE(my_DeviceSetReport, IOHIDDeviceSetReport)
INTERPOSE(my_DeviceRegisterInput, IOHIDDeviceRegisterInputReportCallback)
