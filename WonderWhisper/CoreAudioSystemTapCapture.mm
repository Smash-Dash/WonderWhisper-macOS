#import "CoreAudioSystemTapCapture.h"

namespace {

constexpr NSUInteger kStartAttempts = 3;

bool IsFloatPCM(const AudioStreamBasicDescription &format) {
  return format.mFormatID == kAudioFormatLinearPCM
    && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
    && format.mBitsPerChannel == 32
    && format.mSampleRate > 0
    && format.mChannelsPerFrame > 0;
}

}  // namespace

@implementation HWSystemAudioTapCapture {
  id<HWSystemTapHardware> _hardware;
  /// Start, stop and format changes run here one at a time. It may wait for `_deliveryQueue`,
  /// never the other way round.
  dispatch_queue_t _controlQueue;
  dispatch_queue_t _deliveryQueue;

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
  return [self initWithHardware:[[HWCoreAudioTapHardware alloc] init]];
}

- (instancetype)initWithHardware:(id<HWSystemTapHardware>)hardware {
  self = [super init];
  if (self != nil) {
    dispatch_queue_attr_t attributes = dispatch_queue_attr_make_with_qos_class(
      DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0
    );
    _hardware = hardware;
    _controlQueue = dispatch_queue_create(
      "com.wonderwhisper.meeting.system-tap-control", attributes
    );
    _deliveryQueue = dispatch_queue_create(
      "com.wonderwhisper.meeting.system-tap-delivery", attributes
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

- (BOOL)startWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                      error:(NSError **)error {
  __block NSError *failure = nil;
  dispatch_sync(_controlQueue, ^{ failure = [self openWithProcessIDs:processIDs]; });
  if (failure != nil && error != nullptr) { *error = failure; }
  return failure == nil;
}

- (void)stop {
  dispatch_sync(_controlQueue, ^{ [self close]; });
}

#pragma mark - On the control queue

/// Opens a new tap, trying again when the device is not ready or does not start.
- (nullable NSError *)openWithProcessIDs:(NSArray<NSNumber *> *)processIDs {
  [self close];
  HWSystemAudioTapSamplesHandler handler = self.samplesHandler;
  for (NSUInteger attempt = 1;; ++attempt) {
    _activeHandler = handler;
    useconds_t retryDelay = 0;
    NSError *error = [self tryOpenWithProcessIDs:processIDs attempt:attempt retryDelay:&retryDelay];
    if (error == nil) { return nil; }
    [self close];
    if (retryDelay == 0 || attempt == kStartAttempts) { return error; }
    usleep(retryDelay);
  }
}

/// `retryDelay` is set when trying again may help.
- (nullable NSError *)tryOpenWithProcessIDs:(NSArray<NSNumber *> *)processIDs
                                    attempt:(NSUInteger)attempt
                                 retryDelay:(useconds_t *)retryDelay {
  NSError *error = nil;
  if (![_hardware createTapForProcessIDs:processIDs tapID:&_tapID error:&error]) { return error; }
  // Listening starts before the format is first read, so no change is missed.
  OSStatus status = [self listenForFormatChanges];
  if (status != kAudioHardwareNoError) {
    return HWSystemTapStatusError(status, @"Monitoring the system audio tap format");
  }
  if (![_hardware createDeviceForTap:_tapID deviceID:&_deviceID error:&error]) { return error; }

  if (![self waitForInputStream]) {
    *retryDelay = 100'000;
    return [NSError errorWithDomain:HWSystemAudioTapErrorDomain
                               code:-2
                           userInfo:@{
      NSLocalizedDescriptionKey: @"The system audio input device did not become ready."
    }];
  }
  double sampleRate = 0;
  error = [self readSampleRate:&sampleRate];
  if (error != nil) { return error; }
  error = [self startIOWithSampleRate:sampleRate];
  if (error != nil) { *retryDelay = static_cast<useconds_t>(attempt * 150'000); }
  return error;
}

- (BOOL)waitForInputStream {
  for (int attempt = 0; attempt < 100; ++attempt) {
    if ([_hardware deviceHasInputStream:_deviceID]) { return YES; }
    usleep(10'000);
  }
  return NO;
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
