#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static const void *BarSliderControllerKey = &BarSliderControllerKey;

@interface BarSliderController : NSObject
@property(nonatomic, weak) NSView *row;
@property(nonatomic, copy) void (^done)(void);
@property(nonatomic, strong) NSMutableArray<NSView *> *hidden;
@property(nonatomic) AudioDeviceID audioDevice;
@property(nonatomic) BOOL brightness;
@property(nonatomic) BOOL finished;
@property(nonatomic) void *displayServices;
- (void)slide:(NSSlider *)sender;
- (void)finish:(id)sender;
- (void)mute:(id)sender;
@end

@implementation BarSliderController

- (nullable NSNumber *)brightnessValue:(NSNumber *)setValue {
    if (!self.displayServices) {
        self.displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY | RTLD_LOCAL);
    }
    if (!self.displayServices) return nil;
    CGDirectDisplayID displays[16] = {0};
    uint32_t count = 0;
    if (CGGetActiveDisplayList(16, displays, &count) != kCGErrorSuccess) return nil;
    CGDirectDisplayID internal = 0;
    for (uint32_t i = 0; i < count; i++) {
        if (CGDisplayIsBuiltin(displays[i])) { internal = displays[i]; break; }
    }
    if (!internal) return nil;
    if (setValue) {
        typedef int32_t (*SetBrightness)(CGDirectDisplayID, float);
        SetBrightness set = (SetBrightness)dlsym(self.displayServices, "DisplayServicesSetBrightness");
        return set && set(internal, setValue.floatValue) == 0 ? setValue : nil;
    }
    typedef int32_t (*GetBrightness)(CGDirectDisplayID, float *);
    GetBrightness get = (GetBrightness)dlsym(self.displayServices, "DisplayServicesGetBrightness");
    float value = 0;
    return get && get(internal, &value) == 0 ? @(value) : nil;
}

- (nullable NSNumber *)volumeValue:(NSNumber *)setValue {
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    OSStatus status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &device);
    if (status != noErr || device == kAudioObjectUnknown) return nil;
    if (setValue && self.audioDevice != device) return nil;
    address.mSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume;
    address.mScope = kAudioDevicePropertyScopeOutput;
    Float32 value = setValue ? setValue.floatValue : 0;
    if (setValue) {
        status = AudioObjectSetPropertyData(device, &address, 0, NULL, sizeof(value), &value);
    } else {
        status = AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &value);
    }
    if (status != noErr) return nil;
    self.audioDevice = device;
    return @(value);
}

- (nullable NSNumber *)muteValue:(NSNumber *)setValue {
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &device) != noErr || device == kAudioObjectUnknown) return nil;
    if (setValue && self.audioDevice != device) return nil;
    address.mSelector = kAudioDevicePropertyMute;
    address.mScope = kAudioDevicePropertyScopeOutput;
    UInt32 muted = setValue ? (setValue.boolValue ? 1u : 0u) : 0u;
    size = sizeof(muted);
    OSStatus status = setValue
        ? AudioObjectSetPropertyData(device, &address, 0, NULL, size, &muted)
        : AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &muted);
    if (status != noErr) return nil;
    self.audioDevice = device;
    return @(muted != 0);
}

- (void)slide:(NSSlider *)sender {
    NSNumber *value = @(sender.floatValue);
    if (self.brightness) [self brightnessValue:value];
    else [self volumeValue:value];
}

- (void)finish:(id)sender {
    if (self.finished) return;
    self.finished = YES;
    NSView *row = self.row;
    for (NSView *view in self.hidden) view.hidden = NO;
    for (NSView *view in [row.subviews copy]) {
        if (view.tag == 90210) [view removeFromSuperview];
    }
    if (row) objc_setAssociatedObject(row, BarSliderControllerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (self.displayServices) { dlclose(self.displayServices); self.displayServices = NULL; }
    void (^done)(void) = self.done;
    self.done = nil;
    if (done) done();
}

- (void)mute:(id)sender {
    NSNumber *current = [self muteValue:nil];
    if (current) [self muteValue:@(!current.boolValue)];
}

@end

void BarShowSlider(NSView *row, BOOL brightness, void (^done)(void)) {
    if (!row) { if (done) done(); return; }
    BarSliderController *controller = [BarSliderController new];
    controller.row = row;
    controller.brightness = brightness;
    controller.done = [done copy];
    controller.hidden = [NSMutableArray array];
    NSNumber *value = brightness ? [controller brightnessValue:nil] : [controller volumeValue:nil];
    if (!value) {
        if (controller.displayServices) dlclose(controller.displayServices);
        if (done) done();
        return;
    }
    for (NSView *view in row.subviews) {
        if (NSMaxX(view.frame) > 516) {
            view.hidden = YES;
            [controller.hidden addObject:view];
        }
    }
    NSSlider *slider = [NSSlider sliderWithValue:value.doubleValue minValue:0 maxValue:1 target:controller action:@selector(slide:)];
    slider.frame = NSMakeRect(526, 0, 380, 30);
    slider.tag = 90210;
    slider.continuous = YES;
    slider.accessibilityLabel = brightness ? @"Screen brightness" : @"Output volume";
    slider.wantsLayer = YES;
    [row addSubview:slider];

    NSButton *finish = [NSButton buttonWithTitle:@"Done" target:controller action:@selector(finish:)];
    finish.frame = NSMakeRect(916, 0, 84, 30);
    finish.tag = 90210;
    finish.bezelStyle = NSBezelStyleRounded;
    finish.wantsLayer = YES;
    finish.accessibilityLabel = @"Close control slider";
    [row addSubview:finish];

    if (!brightness && [controller muteValue:nil]) {
        NSButton *mute = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"speaker.slash.fill" accessibilityDescription:@"Toggle mute"] target:controller action:@selector(mute:)];
        mute.frame = NSMakeRect(456, 0, 62, 30);
        mute.tag = 90210;
        mute.bezelStyle = NSBezelStyleRounded;
        mute.wantsLayer = YES;
        mute.accessibilityLabel = @"Toggle output mute";
        [row addSubview:mute];
    }
    objc_setAssociatedObject(row, BarSliderControllerKey, controller, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
