#import <Foundation/Foundation.h>

#import "SystemTapHardware.h"
#import "SystemTapRun.h"

NS_ASSUME_NONNULL_BEGIN

/// Captures outgoing process audio before it reaches the selected output device.
///
/// An empty process list creates a global tap that excludes WonderWhisper. A non-empty
/// list captures only those process identifiers.
@interface HWSystemAudioTapCapture : NSObject

/// Read when capture starts.
@property(atomic, copy, nullable) HWSystemAudioTapSamplesHandler samplesHandler;
/// Capture stopped by itself: the tap's format changed and it could not go on. Called on a
/// private queue; do not call `stop` or `start` from it directly.
@property(atomic, copy, nullable) void (^interruptionHandler)(NSError *error);

- (instancetype)init;
- (instancetype)initWithHardware:(id<HWSystemTapHardware>)hardware NS_DESIGNATED_INITIALIZER;

- (BOOL)startWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                      error:(NSError **)error;
/// Returns once all captured audio has been delivered. Not from `samplesHandler`.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
