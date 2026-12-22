#import "SystemTapRun.h"

#import <CoreAudio/HostTime.h>
#import <vector>

namespace {

constexpr uint64_t kDrainInterval = 20 * NSEC_PER_MSEC;
constexpr uint64_t kDrainLeeway = 5 * NSEC_PER_MSEC;
constexpr double kCallbackTimeoutSeconds = 1;

}  // namespace

@implementation HWSystemTapRun {
  HWSystemAudioTapSamplesHandler _handler;
  dispatch_queue_t _queue;
  dispatch_source_t _timer;
  std::vector<float> _batchSamples;
  BOOL _mayStillBeCalled;
}

- (nullable instancetype)initWithSampleRate:(double)sampleRate
                                      queue:(dispatch_queue_t)queue
                                    handler:(nullable HWSystemAudioTapSamplesHandler)handler {
  self = [super init];
  if (self == nil) { return nil; }
  _ring = HWSystemTapRingCreate(sampleRate, HWSystemTapFrameCapacity, HWSystemTapPacketCapacity);
  if (_ring == nullptr) { return nil; }
  _sampleRate = sampleRate;
  _queue = queue;
  _handler = [handler copy];
  _batchSamples.resize(HWSystemTapMaximumSliceFrames);

  _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
  dispatch_source_set_timer(
    _timer, dispatch_time(DISPATCH_TIME_NOW, kDrainInterval), kDrainInterval, kDrainLeeway
  );
  __weak HWSystemTapRun *weakSelf = self;
  dispatch_source_set_event_handler(_timer, ^{ [weakSelf drain]; });
  dispatch_resume(_timer);
  return self;
}

- (void)dealloc {
  if (_timer != nil) { dispatch_source_cancel(_timer); }
  if (_ring != nullptr && !_mayStillBeCalled) { HWSystemTapRingDestroy(_ring); }
}

- (void)closeAfterIOProcWasDestroyed:(BOOL)wasDestroyed {
  BOOL callbackReturned = HWSystemTapRingClose(_ring, kCallbackTimeoutSeconds);
  _mayStillBeCalled = !wasDestroyed || !callbackReturned;
}

- (void)deliverRemaining {
  dispatch_source_cancel(_timer);
  dispatch_sync(_queue, ^{
    [self drain];
    HWSystemTapLoss loss = HWSystemTapRingTakeTrailingLoss(self.ring);
    if (loss.packets > 0) { [self deliver:NSData.data hostTime:NAN lossBefore:loss]; }
  });
}

/// On the delivery queue. An empty ring only means that no audio has arrived yet.
- (void)drain {
  HWSystemTapBatch batch = {};
  while (HWSystemTapRingRead(
    _ring, _batchSamples.data(), HWSystemTapMaximumSliceFrames, &batch
  )) {
    @autoreleasepool {
      double hostTime = batch.hostTime == 0
        ? NAN
        : static_cast<double>(AudioConvertHostTimeToNanos(batch.hostTime)) / NSEC_PER_SEC;
      NSData *samples = [NSData dataWithBytes:_batchSamples.data()
                                       length:batch.frames * sizeof(float)];
      [self deliver:samples hostTime:hostTime lossBefore:batch.lossBefore];
    }
  }
}

- (void)deliver:(NSData *)samples hostTime:(double)hostTime lossBefore:(HWSystemTapLoss)loss {
  if (_handler != nil) { _handler(samples, _sampleRate, hostTime, loss); }
}

@end
