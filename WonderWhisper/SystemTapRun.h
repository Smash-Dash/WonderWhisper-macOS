#import <Foundation/Foundation.h>

#import "SystemTapRing.h"

NS_ASSUME_NONNULL_BEGIN

/// Receives mono Float32 audio in order, on the tap's delivery queue.
///
/// `hostTime` is the first sample's time in seconds, or NaN when Core Audio gave none.
/// `lossBefore` is what was dropped since the previous call. `samples` is empty when a run ended
/// on a loss with no audio after it.
typedef void (^HWSystemAudioTapSamplesHandler)(
  NSData *samples,
  double sampleRate,
  double hostTime,
  HWSystemTapLoss lossBefore
);

/// One run of the IOProc at one sample rate: the ring it writes to and the timer that empties it.
@interface HWSystemTapRun : NSObject

@property(nonatomic, readonly) double sampleRate;
/// Client data for the IOProc. Lives as long as this object.
@property(nonatomic, readonly) HWSystemTapRing *ring;

- (instancetype)init NS_UNAVAILABLE;
/// Nil when the rate is not supported. Delivers on `queue` from now on.
- (nullable instancetype)initWithSampleRate:(double)sampleRate
                                      queue:(dispatch_queue_t)queue
                                    handler:(nullable HWSystemAudioTapSamplesHandler)handler
  NS_DESIGNATED_INITIALIZER;

/// Call once Core Audio was told to stop and forget the IOProc, with whether it did. Refuses
/// further audio and waits for a callback still running. If one may still come, the ring is never
/// freed: a small leak instead of a write to freed memory.
- (void)closeAfterIOProcWasDestroyed:(BOOL)wasDestroyed;

/// Delivers everything still in the ring and any loss at its end, then returns. Not from `queue`.
- (void)deliverRemaining;

@end

NS_ASSUME_NONNULL_END
