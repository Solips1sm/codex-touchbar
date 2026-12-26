#import <AVFoundation/AVFoundation.h>

// Called on the controls queue. Only the normalized level crosses to AppKit.
void MeterSetActive(BOOL active, void (^sample)(CGFloat)) {
    static AVAudioEngine *engine;
    if (!active) {
        if (engine) {
            [engine stop];
            [engine.inputNode removeTapOnBus:0];
            engine=nil;
        }
        return;
    }
    if (engine) return;
    AVAuthorizationStatus permission=[AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
    if (permission==AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) { (void)granted; }];
        return;
    }
    if (permission!=AVAuthorizationStatusAuthorized) return;
    AVAudioEngine *candidate=[AVAudioEngine new];
    AVAudioInputNode *input=candidate.inputNode;
    AVAudioFormat *format=[input outputFormatForBus:0];
    if (!format.channelCount || !format.sampleRate) return;
    [input installTapOnBus:0 bufferSize:1024 format:format block:^(AVAudioPCMBuffer *buffer, AVAudioTime *time) {
        (void)time;
        const float *values=buffer.floatChannelData ? buffer.floatChannelData[0] : NULL;
        if (!values || !buffer.frameLength) return;
        double energy=0;
        for (AVAudioFrameCount i=0;i<buffer.frameLength;i++) energy+=values[i]*values[i];
        CGFloat rms=MAX(0.,sqrt(energy/buffer.frameLength)-.006);
        CGFloat level=pow(rms/(rms+.085),.82);
        dispatch_async(dispatch_get_main_queue(),^{ sample(level); });
    }];
    if ([candidate startAndReturnError:nil]) engine=candidate;
    else [input removeTapOnBus:0];
}
