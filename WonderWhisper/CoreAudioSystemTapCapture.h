#import <Foundation/Foundation.h>

#import "SystemTapHardware.h"
#import "SystemTapRun.h"
#import "SystemTapStartAttempt.h"

NS_ASSUME_NONNULL_BEGIN

/// Captures outgoing process audio before it reaches the selected output device.
///
/// An empty process list creates a global tap that excludes WonderWhisper. A non-empty
/// list captures only those process identifiers.
@interface HWSystemAudioTapCapture : NSObject

/// Read when capture starts.
@property(atomic, copy, nullable) HWSystemAudioTapSamplesHandler samplesHandler;
/// Capture stopped by itself: the tap's format changed and it could not go on. Called on a
/// private queue.
@property(atomic, copy, nullable) void (^interruptionHandler)(NSError *error);

- (instancetype)init;
/// `readinessTimeout` limits each wait for the device's input stream. The stream is checked on
/// every notification, and every `recheckInterval` in case one does not come.
- (instancetype)initWithHardware:(id<HWSystemTapHardware>)hardware
                readinessTimeout:(NSTimeInterval)readinessTimeout
                 recheckInterval:(NSTimeInterval)recheckInterval NS_DESIGNATED_INITIALIZER;

/// Starts capture without blocking the caller; all waiting happens on a private queue. A later
/// start or stop cancels this one. Calls back exactly once. On an error, including cancellation,
/// nothing is left running.
- (void)startWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                    attempt:(HWSystemTapStartAttempt *)attempt
          completionHandler:(void (^)(NSError *_Nullable error))completionHandler;
/// Calls back once capture has stopped and all captured audio has been delivered.
- (void)stopWithCompletionHandler:(void (^)(void))completionHandler;

@end

NS_ASSUME_NONNULL_END
