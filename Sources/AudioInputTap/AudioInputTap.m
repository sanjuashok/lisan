#import "AudioInputTap.h"
#import <os/log.h>

static os_log_t microphoneLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("app.lisan.mac", "Microphone");
    });
    return log;
}

static NSError *microphoneError(NSString *message) {
    return [NSError errorWithDomain:@"app.lisan.mac.microphone" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation LisanMicrophone

+ (BOOL)startEngine:(AVAudioEngine *)engine tap:(AVAudioNodeTapBlock)tap error:(NSError **)error {
    BOOL installed = NO;
    BOOL started = NO;
    // An input can disappear between validation and startup. Older AVFAudio
    // APIs raise NSException, which a Swift do/catch cannot intercept.
    @try {
        AVAudioInputNode *input = engine.inputNode;
        AVAudioFormat *hardware = [input inputFormatForBus:0];
        AVAudioFormat *bus = [input outputFormatForBus:0];
        os_log(microphoneLog(), "Lisan microphone startup: hardware %{public}.0f Hz/%{public}u ch, bus %{public}.0f Hz/%{public}u ch",
                    hardware.sampleRate, hardware.channelCount, bus.sampleRate, bus.channelCount);
        if (!(hardware.sampleRate > 0) || hardware.channelCount == 0) {
            if (error) *error = microphoneError(@"No microphone input is available. Check your sound input device.");
            return NO;
        }

        // nil follows the current bus format, including a route change during startup.
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 270000
        if (@available(macOS 27.0, *)) {
            installed = [input installTapOnBus:0 bufferSize:1024 format:nil error:error block:tap];
        } else
#endif
        {
            [input installTapOnBus:0 bufferSize:1024 format:nil block:tap];
            installed = YES;
        }
        if (installed) started = [engine startAndReturnError:error];
        return started;
    } @catch (NSException *exception) {
        os_log_error(microphoneLog(), "Lisan microphone startup exception: %{public}@", exception.name);
        if (error) *error = microphoneError(@"The microphone changed during startup. Hold your shortcut again.");
        return NO;
    } @finally {
        if (installed && !started) [self stopEngine:engine];
    }
}

+ (void)stopEngine:(AVAudioEngine *)engine {
    @try {
        [engine stop];
        [engine.inputNode removeTapOnBus:0];
    } @catch (NSException *exception) {
        // This engine is discarded on stop, including when the device vanishes.
        os_log_error(microphoneLog(), "Lisan microphone shutdown exception: %{public}@", exception.name);
    }
}
@end
