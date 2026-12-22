#import "CoreAudioSystemTapCapture.h"

namespace {

constexpr NSUInteger kStartAttempts = 3;
constexpr NSTimeInterval kReadinessTimeout = 1;
constexpr NSTimeInterval kRecheckInterval = 0.05;

bool IsFloatPCM(const AudioStreamBasicDescription &format) {
  return format.mFormatID == kAudioFormatLinearPCM
    && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    && format.mBitsPerChannel == 32
    && format.mSampleRate > 0
    && format.mChannelsPerFrame > 0;
}

NSError *CancelledError() {
  return [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
}

}  // namespace

@implementation HWSystemAudioTapCapture {
  id<HWSystemTapHardware> _hardware;
  NSTimeInterval _readinessTimeout;
  NSTimeInterval _recheckInterval;
  /// Start, stop and format changes run here one at a time. It may wait for `_deliveryQueue`,
  /// never the other way round.
  dispatch_queue_t _controlQueue;
  dispatch_queue_t _deliveryQueue;
  /// Receives stream notifications while _controlQueue waits for them.
  dispatch_queue_t _eventQueue;

  /// Guards _currentAttempt and the order of requests on _controlQueue.
  NSLock *_requestLock;
  HWSystemTapStartAttempt *_currentAttempt;

  // Only touched on _controlQueue, and in dealloc.
  AudioObjectID _tapID;
  AudioObjectID _deviceID;
  AudioDeviceIOProcID _ioProcID;
  HWSystemTapRun *_run;
  HWSystemAudioTapSamplesHandler _activeHandler;
  AudioObjectPropertyListenerBlock _formatListener;
  /// Changes when a tap is closed, so its late format notifications are ignored.
  NSUInteger _tapGeneration;
}

- (instancetype)init {
  return [self initWithHardware:[[HWCoreAudioTapHardware alloc] init]
               readinessTimeout:kReadinessTimeout
                recheckInterval:kRecheckInterval];
}

- (instancetype)initWithHardware:(id<HWSystemTapHardware>)hardware
                readinessTimeout:(NSTimeInterval)readinessTimeout
                 recheckInterval:(NSTimeInterval)recheckInterval {
  self = [super init];
  if (self != nil) {
    dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(
      DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0
    );
    _hardware = hardware;
    _readinessTimeout = readinessTimeout;
    _recheckInterval = recheckInterval;
    _requestLock = [[NSLock alloc] init];
    _controlQueue = dispatch_queue_create(
      "com.wonderwhisper.meeting.system-tap-control", attributes
    );
    _deliveryQueue = dispatch_queue_create(
      "com.wonderwhisper.meeting.system-tap-delivery", attributes
    );
    _eventQueue = dispatch_queue_create(
      "com.wonderwhisper.meeting.system-tap-events", attributes
    );
    _tapID = kAudioObjectUnknown;
    _deviceID = kAudioObjectUnknown;
  }
  return self;
}

- (void)dealloc {
  // Nothing else can reach this object now, so no queue is needed. It may be running on either
  // queue, so audio still waiting is dropped rather than delivered.
  [self stopIO];
  [self destroyTap];
}

- (void)startWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                    attempt:(HWSystemTapStartAttempt *)attempt
          completionHandler:(void (^)(NSError *_Nullable error))completionHandler {
  HWSystemAudioTapSamplesHandler handler = self.samplesHandler;
  [self replaceAttemptWith:attempt thenPerform:^{
    completionHandler([self openWithProcessIDs:processIDs handler:handler attempt:attempt]);
  }];
}

- (void)stopWithCompletionHandler:(void (^)(void))completionHandler {
  [self replaceAttemptWith:nil thenPerform:^{
    [self close];
    completionHandler();
  }];
}

/// Cancels a start still in progress, which frees the control queue for `request`. Requests run
/// in the order in which they replaced each other.
- (void)replaceAttemptWith:(nullable HWSystemTapStartAttempt *)attempt
               thenPerform:(dispatch_block_t)request {
  [_requestLock lock];
  [_currentAttempt cancel];
  _currentAttempt = attempt;
  dispatch_async(_controlQueue, request);
  [_requestLock unlock];
}

#pragma mark - On the control queue

/// Opens a new tap, trying again when the device is not ready or does not start.
- (nullable NSError *)openWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                                 handler:(nullable HWSystemAudioTapSamplesHandler)handler
                                 attempt:(HWSystemTapStartAttempt *)attempt {
  // A cancelled start changes nothing: the running tap may already belong to a newer one.
  if (attempt.isCancelled) { return CancelledError(); }
  [self close];
  for (NSUInteger round = 1;; ++round) {
    _activeHandler = handler;
    NSTimeInterval retryDelay = 0;
    NSError *error = [self tryOpenWithProcessIDs:processIDs
                                           round:round
                                         attempt:attempt
                                      retryDelay:&retryDelay];
    if (error == nil && !attempt.isCancelled) { return nil; }
    [self close];
    if (attempt.isCancelled) { return CancelledError(); }
    if (retryDelay == 0 || round == kStartAttempts) { return error; }
    [attempt pauseFor:retryDelay];
    if (attempt.isCancelled) { return CancelledError(); }
  }
}

/// `retryDelay` is set when trying again may help. Any Core Audio call here can take a while, so
/// cancellation is checked between them; the caller closes whatever was made.
- (nullable NSError *)tryOpenWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                                      round:(NSUInteger)round
                                    attempt:(HWSystemTapStartAttempt *)attempt
                                 retryDelay:(NSTimeInterval *)retryDelay {
  NSError *error = nil;
  if (![_hardware createTapForProcessIDs:processIDs tapID:&_tapID error:&error]) { return error; }
  // Listening starts before the format is first read, so no change is missed.
  OSStatus status = [self listenForFormatChanges];
  if (status != kAudioHardwareNoError) {
    return HWSystemTapStatusError(status, @"Monitoring the system audio tap format");
  }
  if (attempt.isCancelled) { return CancelledError(); }
  if (![_hardware createDeviceForTap:_tapID deviceID:&_deviceID error:&error]) { return error; }

  if (![self waitForInputStreamDuring:attempt]) {
    *retryDelay = 0.1;
    return [NSError errorWithDomain:HWSystemAudioTapErrorDomain
                               code:-2
                           userInfo:@{
      NSLocalizedDescriptionKey: @"The system audio input device did not become ready."
    }];
  }
  if (attempt.isCancelled) { return CancelledError(); }
  double sampleRate = 0;
  error = [self readSampleRate:&sampleRate];
  if (error != nil) { return error; }
  error = [self startIOWithSampleRate:sampleRate];
  if (error != nil) { *retryDelay = 0.15 * round; }
  return error;
}

/// Waits until the device has an input stream; an output stream alone is not enough. False on
/// timeout or cancellation.
- (BOOL)waitForInputStreamDuring:(HWSystemTapStartAttempt *)attempt {
  // Listening starts before the first check, and the count is read before each check, so a stream
  // that appears at any moment is seen.
  AudioObjectPropertyListenerBlock listener = ^(UInt32, const AudioObjectPropertyAddress *) {
    [attempt wake];
  };
  OSStatus status = [_hardware addListener:listener
                               forProperty:kAudioDevicePropertyStreams
                                  ofObject:_deviceID
                                     queue:_eventQueue];
  NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + _readinessTimeout;
  NSUInteger wakes = attempt.wakeCount;
  BOOL isReady = [_hardware deviceHasInputStream:_deviceID];
  while (!isReady && !attempt.isCancelled) {
    NSTimeInterval remaining = deadline - NSProcessInfo.processInfo.systemUptime;
    if (remaining > 0) {
      [attempt waitForWakeAfter:wakes timeout:MIN(remaining, _recheckInterval)];
    }
    wakes = attempt.wakeCount;
    isReady = [_hardware deviceHasInputStream:_deviceID];
    // Out of time: that was the last look.
    if (remaining <= 0) { break; }
  }
  if (status == kAudioHardwareNoError) {
    [_hardware removeListener:listener
                  forProperty:kAudioDevicePropertyStreams
                     ofObject:_deviceID
                        queue:_eventQueue];
  }
  return isReady;
}

/// Stops and forgets everything, delivering all captured audio first.
- (void)close {
  HWSystemTapRun *run = [self stopIO];
  [self stopListeningForFormatChanges];
  [run deliverRemaining];
  [self destroyTap];
  _activeHandler = nil;
}

- (nullable NSError *)startIOWithSampleRate:(double)sampleRate {
  HWSystemTapRun *run = [[HWSystemTapRun alloc] initWithSampleRate:sampleRate
                                                             queue:_deliveryQueue
                                                           handler:_activeHandler];
  if (run == nil) {
    return HWSystemTapStatusError(
      kAudioDeviceUnsupportedFormatError, @"Preparing system audio capture"
    );
  }
  _run = run;
  OSStatus status = [_hardware createIOProcID:&_ioProcID onDevice:_deviceID ring:run.ring];
  if (status == kAudioHardwareNoError) {
    status = [_hardware startIOProcID:_ioProcID onDevice:_deviceID];
  }
  return status == kAudioHardwareNoError
    ? nil
    : HWSystemTapStatusError(status, @"Starting system audio capture");
}

/// Stops the IOProc and makes sure that no callback is running or can come. Returns the run,
/// which still holds the audio that was not delivered yet.
- (nullable HWSystemTapRun *)stopIO {
  HWSystemTapRun *run = _run;
  _run = nil;
  if (run == nil) { return nil; }
  OSStatus status = kAudioHardwareNoError;
  if (_ioProcID != nullptr) {
    [_hardware stopIOProcID:_ioProcID onDevice:_deviceID];
    status = [_hardware destroyIOProcID:_ioProcID onDevice:_deviceID];
    _ioProcID = nullptr;
  }
  [run closeAfterIOProcWasDestroyed:status == kAudioHardwareNoError];
  return run;
}

- (void)destroyTap {
  [self stopListeningForFormatChanges];
  if (_deviceID != kAudioObjectUnknown) { [_hardware destroyDevice:_deviceID]; }
  _deviceID = kAudioObjectUnknown;
  if (_tapID != kAudioObjectUnknown) { [_hardware destroyTap:_tapID]; }
  _tapID = kAudioObjectUnknown;
}

#pragma mark - Format changes, on the control queue

- (OSStatus)listenForFormatChanges {
  NSUInteger generation = _tapGeneration;
  __weak HWSystemAudioTapCapture *weakSelf = self;
  AudioObjectPropertyListenerBlock listener = ^(UInt32, const AudioObjectPropertyAddress *) {
    [weakSelf formatDidChangeForGeneration:generation];
  };
  OSStatus status = [_hardware addListener:listener
                               forProperty:kAudioTapPropertyFormat
                                  ofObject:_tapID
                                     queue:_controlQueue];
  if (status == kAudioHardwareNoError) { _formatListener = listener; }
  return status;
}

- (void)stopListeningForFormatChanges {
  ++_tapGeneration;
  if (_formatListener == nil) { return; }
  [_hardware removeListener:_formatListener
                forProperty:kAudioTapPropertyFormat
                   ofObject:_tapID
                      queue:_controlQueue];
  _formatListener = nil;
}

- (nullable NSError *)readSampleRate:(double *)sampleRate {
  AudioStreamBasicDescription format = {};
  OSStatus status = [_hardware readFormat:&format ofTap:_tapID];
  if (status == kAudioHardwareNoError && !IsFloatPCM(format)) { status = kAudio_ParamError; }
  if (status != kAudioHardwareNoError) {
    return HWSystemTapStatusError(status, @"Reading the system audio tap format");
  }
  *sampleRate = format.mSampleRate;
  return nil;
}

/// A new rate needs a new run: the old audio is delivered at the old rate first. The number of
/// channels may change freely, because the ring reads it from every buffer.
- (void)formatDidChangeForGeneration:(NSUInteger)generation {
  if (generation != _tapGeneration || _deviceID == kAudioObjectUnknown) { return; }
  double sampleRate = 0;
  NSError *error = [self readSampleRate:&sampleRate];
  if (error == nil && _run.sampleRate == sampleRate) { return; }
  [[self stopIO] deliverRemaining];
  if (error == nil) { error = [self startIOWithSampleRate:sampleRate]; }
  if (error == nil) { return; }
  [[self stopIO] deliverRemaining];
  void (^interruptionHandler)(NSError *) = self.interruptionHandler;
  if (interruptionHandler != nil) { interruptionHandler(error); }
}

@end
