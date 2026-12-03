#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

@interface LisanMicrophone : NSObject
+ (BOOL)startEngine:(AVAudioEngine *)engine
                tap:(AVAudioNodeTapBlock)tap
              error:(NSError **)error NS_SWIFT_NAME(start(_:tap:));
+ (void)stopEngine:(AVAudioEngine *)engine NS_SWIFT_NAME(stop(_:));
@end

NS_ASSUME_NONNULL_END
