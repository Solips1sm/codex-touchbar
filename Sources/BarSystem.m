#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static const void *BarSliderControllerKey = &BarSliderControllerKey;

@interface BarSliderController : NSObject
@property(nonatomic) AudioDeviceID audioDevice;
@property(nonatomic) void *displayServices;
- (void)slide:(NSSlider *)sender;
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

- (void)dealloc {
    if (_displayServices) dlclose(_displayServices);
}

- (void)slide:(NSSlider *)sender {
    NSNumber *value=@(sender.floatValue);
    if (sender.tag==1) [self brightnessValue:value];
    else [self volumeValue:value];
}

- (void)displayMute:(NSButton *)button {
    NSNumber *muted=[self muteValue:nil];
    button.enabled=muted!=nil;
    button.bezelColor=muted.boolValue ? NSColor.controlAccentColor : nil;
    button.accessibilityLabel=muted.boolValue ? @"Unmute output" : @"Mute output";
    button.needsDisplay=YES;
}

- (void)mute:(NSButton *)sender {
    NSNumber *current=[self muteValue:nil];
    if (current) [self muteValue:@(!current.boolValue)];
    [self displayMute:sender];
}
@end

void BarSystemControls(NSView *panel, NSButton *mute) {
    BarSliderController *controller=[BarSliderController new];
    objc_setAssociatedObject(panel,BarSliderControllerKey,controller,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (NSInteger i=0;i<2;i++) {
        NSString *name=i ? @"Output volume" : @"Screen brightness";
        NSNumber *value=i ? [controller volumeValue:nil] : [controller brightnessValue:nil];
        NSImage *symbol=[NSImage imageWithSystemSymbolName:i ? @"speaker.wave.2.fill" : @"sun.max.fill" accessibilityDescription:nil];
        NSImageView *icon=[NSImageView imageViewWithImage:symbol];
        CGFloat x=60+i*425;
        icon.frame=NSMakeRect(x,5,24,20);
        icon.contentTintColor=NSColor.whiteColor;
        [panel addSubview:icon];
        NSSlider *slider=[NSSlider sliderWithValue:value.doubleValue minValue:0 maxValue:1 target:controller action:@selector(slide:)];
        slider.frame=NSMakeRect(x+34,0,362,30);
        slider.enabled=value!=nil;
        slider.tag=i+1;
        slider.continuous=YES;
        slider.accessibilityLabel=name;
        [panel addSubview:slider];
    }
    mute.target=controller;
    mute.action=@selector(mute:);
    [controller displayMute:mute];
}
