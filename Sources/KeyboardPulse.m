#import <AppKit/AppKit.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDManager.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <objc/runtime.h>

@interface KBPClient : NSObject
- (NSArray<NSNumber *> *)copyKeyboardBacklightIDs;
- (float)brightnessForKeyboard:(uint64_t)keyboard;
- (BOOL)setBrightness:(float)value fadeSpeed:(int)speed commit:(_Bool)commit forKeyboard:(uint64_t)keyboard;
- (BOOL)isKeyboardBuiltIn:(uint64_t)keyboard;
@end

static KBPClient *KBPClientInstance;
static NSTimer *KBPulseTimer;
static NSTimer *KBRestoreTimer;
static BOOL KBPulseRequested;
static BOOL KBPulseDimmed;
static uint64_t KBPulseKeyboard;
static float KBPulseOriginal;
static float KBPulseTarget;
static void KBPulseTick(void);

static BOOL KBPClamshellOpen(void) {
    io_service_t root=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPMrootDomain"));
    if (!root) return NO;
    CFTypeRef value=IORegistryEntryCreateCFProperty(root,CFSTR("AppleClamshellState"),kCFAllocatorDefault,0);
    IOObjectRelease(root);
    BOOL open=value && CFGetTypeID(value)==CFBooleanGetTypeID() && !CFBooleanGetValue(value);
    if (value) CFRelease(value);
    return open;
}

static BOOL KBPScreenIsLit(void) {
    void *handle=dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",RTLD_LAZY|RTLD_LOCAL);
    if (!handle) return NO;
    CGDirectDisplayID displays[16]={0}; uint32_t count=0; BOOL lit=NO;
    if (CGGetActiveDisplayList(16,displays,&count)==kCGErrorSuccess) {
        typedef int32_t (*GetBrightness)(CGDirectDisplayID,float *);
        GetBrightness get=(GetBrightness)dlsym(handle,"DisplayServicesGetBrightness");
        if (get) for (uint32_t i=0;i<count;i++) if (CGDisplayIsBuiltin(displays[i])) {
            float value=0; lit=get(displays[i],&value)==0 && value>0.001f; break;
        }
    }
    dlclose(handle);
    return lit;
}

static BOOL KBPSafeToPulse(void) {
    NSDateComponents *time=[[NSCalendar currentCalendar] components:NSCalendarUnitHour fromDate:NSDate.date];
    return time.hour>=13 && time.hour<20 && KBPClamshellOpen() && KBPScreenIsLit() &&
           !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}

static void KBPRestore(void) {
    [KBRestoreTimer invalidate]; KBRestoreTimer=nil;
    if (!KBPClientInstance || !KBPulseDimmed) return;
    float current=[KBPClientInstance brightnessForKeyboard:KBPulseKeyboard];
    // Restore only while the level is still the one this pulse wrote. A changed
    // value belongs to the user or the system and must be left untouched.
    if (isfinite(current) && current>0 && fabsf(current-KBPulseTarget)<0.005f)
        [KBPClientInstance setBrightness:KBPulseOriginal fadeSpeed:2 commit:YES forKeyboard:KBPulseKeyboard];
    KBPulseDimmed=NO;
}

static void KBPulseTick(void) {
    if (KBPulseDimmed || !KBPulseRequested || !KBPSafeToPulse()) return;
    NSArray<NSNumber *> *ids=[KBPClientInstance copyKeyboardBacklightIDs];
    for (NSNumber *number in ids) {
        uint64_t key=number.unsignedLongLongValue;
        if (![KBPClientInstance isKeyboardBuiltIn:key]) continue;
        float level=[KBPClientInstance brightnessForKeyboard:key];
        if (!isfinite(level) || level<=0.001f || level>1.0f) return;
        KBPulseKeyboard=key; KBPulseOriginal=level;
        // A brief, softened dip is visible while retaining the user's setting.
        KBPulseTarget=MAX(0.015f,level*0.52f);
        if (KBPulseTarget>=level-0.01f || ![KBPClientInstance setBrightness:KBPulseTarget fadeSpeed:2 commit:NO forKeyboard:key]) return;
        KBPulseDimmed=YES;
        KBRestoreTimer=[NSTimer scheduledTimerWithTimeInterval:0.20 repeats:NO block:^(__unused NSTimer *timer) { KBPRestore(); }];
        return;
    }
}

void UpdateKeyboardPulse(BOOL eligible) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(),^{UpdateKeyboardPulse(eligible);}); return; }
    if (!eligible) {
        KBPulseRequested=NO;
        [KBPulseTimer invalidate]; KBPulseTimer=nil;
        KBPRestore();
        return;
    }
    KBPulseRequested=YES;
    if (!KBPClientInstance) {
        NSBundle *framework=[NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/CoreBrightness.framework"];
        if (![framework load]) return;
        Class cls=NSClassFromString(@"KeyboardBrightnessClient");
        if (!cls) return;
        for (NSString *name in @[@"copyKeyboardBacklightIDs",@"brightnessForKeyboard:",@"setBrightness:fadeSpeed:commit:forKeyboard:",@"isKeyboardBuiltIn:"])
            if (![cls instancesRespondToSelector:NSSelectorFromString(name)]) return;
        KBPClientInstance=(KBPClient *)[[cls alloc] init];
        if (!KBPClientInstance) return;
    }
    if (!KBPulseTimer)
        KBPulseTimer=[NSTimer scheduledTimerWithTimeInterval:1.35 repeats:YES block:^(__unused NSTimer *timer) { KBPulseTick(); }];
}

// The catalog refresh drives the cadence. Never post key events or change modifiers.

static dispatch_queue_t capsQueue;
static IOHIDDeviceRef keyboard;
static IOHIDElementRef led;
static BOOL lit;
static unsigned sequence;
static double nextPair;

static BOOL capsEnabled(void) {
    return (CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState)&kCGEventFlagMaskAlphaShift)!=0;
}

static BOOL writeLight(BOOL on) {
    IOHIDValueRef value=IOHIDValueCreateWithIntegerValue(NULL,led,0,on);
    if (!value) return NO;
    IOReturn result=IOHIDDeviceSetValue(keyboard,led,value);
    CFRelease(value);
    if (result==kIOReturnSuccess) lit=on;
    return result==kIOReturnSuccess;
}

static void releaseLight(void) {
    sequence++;
    if (!keyboard) return;
    if (lit && !capsEnabled()) writeLight(NO);
    IOHIDDeviceClose(keyboard,0);
    CFRelease(led); CFRelease(keyboard);
    keyboard=NULL; led=NULL; lit=NO;
}

static BOOL findLight(void) {
    IOHIDManagerRef manager=IOHIDManagerCreate(NULL,0);
    if (!manager) return NO;
    IOHIDManagerSetDeviceMatching(manager,(__bridge CFDictionaryRef)@{
        @"PrimaryUsagePage":@1, @"PrimaryUsage":@6, @"Built-In":@YES});
    NSSet *devices=CFBridgingRelease(IOHIDManagerCopyDevices(manager));
    CFRelease(manager);
    for (id device in devices) {
        IOHIDDeviceRef k=(__bridge IOHIDDeviceRef)device;
        NSArray *elements=CFBridgingRelease(IOHIDDeviceCopyMatchingElements(k,NULL,0));
        for (id item in elements) {
            IOHIDElementRef e=(__bridge IOHIDElementRef)item;
            if (IOHIDElementGetType(e)!=kIOHIDElementTypeOutput ||
                IOHIDElementGetUsagePage(e)!=kHIDPage_LEDs || IOHIDElementGetUsage(e)!=kHIDUsage_LED_CapsLock) continue;
            if (IOHIDDeviceOpen(k,0)!=kIOReturnSuccess) return NO;
            keyboard=(IOHIDDeviceRef)CFRetain(k);
            led=(IOHIDElementRef)CFRetain(e);
            return YES;
        }
    }
    return NO;
}

static void blink(unsigned token, unsigned step) {
    if (token!=sequence) return;
    if (step==3 || capsEnabled() || !writeLight(step!=1)) { releaseLight(); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(step==1 ? 150 : 130)*NSEC_PER_MSEC),
                   capsQueue,^{ blink(token,step+1); });
}

void UpdateCapsPulse(BOOL waiting) {
    if (!capsQueue) {
        if (!waiting) return;
        capsQueue=dispatch_queue_create("caps.led",DISPATCH_QUEUE_SERIAL);
        // launchd can stop the helper between flashes.
        static dispatch_source_t termination;
        signal(SIGTERM,SIG_IGN);
        termination=dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL,SIGTERM,0,dispatch_get_main_queue());
        dispatch_source_set_event_handler(termination,^{ [NSApp terminate:nil]; });
        dispatch_resume(termination);
    }
    BOOL eligible=waiting && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    dispatch_async(capsQueue,^{
        if (!eligible || capsEnabled()) { releaseLight(); nextPair=0; return; }
        double now=CACurrentMediaTime();
        if (now<nextPair || keyboard) return;
        nextPair=now+3;
        if (!KBPClamshellOpen() || !KBPScreenIsLit()) return;
        if (!findLight()) { nextPair=now+60; return; }
        IOHIDValueRef initial=NULL;
        if (IOHIDDeviceGetValue(keyboard,led,&initial)!=kIOReturnSuccess || !initial ||
            IOHIDValueGetIntegerValue(initial)) { releaseLight(); return; }
        blink(sequence,0);
    });
}

void StopCapsPulse(void) {
    if (capsQueue) dispatch_sync(capsQueue,^{ releaseLight(); });
}
