#import "SystemTapHardware.h"

#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <vector>

NSErrorDomain const HWSystemAudioTapErrorDomain = @"com.wonderwhisper.system-audio-tap";

NSError *HWSystemTapStatusError(OSStatus status, NSString *operation) {
  UInt32 bigEndianStatus = CFSwapInt32HostToBig(static_cast<UInt32>(status));
  char statusText[5] = {};
  memcpy(statusText, &bigEndianStatus, 4);
  NSString *readableStatus = [NSString stringWithUTF8String:statusText];
  NSString *message = nil;
  if (readableStatus.length > 0 && [readableStatus rangeOfCharacterFromSet:
      NSCharacterSet.alphanumericCharacterSet.invertedSet].location == NSNotFound) {
    message = [NSString stringWithFormat:@"%@ failed (%@).", operation, readableStatus];
  } else {
    message = [NSString stringWithFormat:@"%@ failed (%d).", operation, status];
  }
  return [NSError errorWithDomain:HWSystemAudioTapErrorDomain
                             code:status
                         userInfo:@{NSLocalizedDescriptionKey: message}];
}

namespace {

AudioObjectPropertyAddress PropertyAddress(AudioObjectPropertySelector selector) {
  return {
    selector,
    kAudioObjectPropertyScopeGlobal,
    kAudioObjectPropertyElementMain
  };
}

AudioObjectID ProcessObjectID(pid_t pid) {
  AudioObjectPropertyAddress address =
    PropertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject);
  AudioObjectID processObject = kAudioObjectUnknown;
  UInt32 outputSize = sizeof(processObject);
  AudioObjectGetPropertyData(
    kAudioObjectSystemObject,
    &address,
    sizeof(pid),
    &pid,
    &outputSize,
    &processObject
  );
  return processObject;
}

BOOL Fail(NSError **error, OSStatus status, NSString *operation) {
  if (error != nullptr) { *error = HWSystemTapStatusError(status, operation); }
  return NO;
}

}  // namespace

@implementation HWCoreAudioTapHardware

- (BOOL)createTapForProcessIDs:(NSArray<NSNumber *> *)processIDs
                         tapID:(AudioObjectID *)tapID
                         error:(NSError **)error {
  NSMutableArray<NSNumber *> *processObjects = [NSMutableArray array];
  for (NSNumber *processID in processIDs) {
    AudioObjectID objectID = ProcessObjectID(processID.intValue);
    if (objectID != kAudioObjectUnknown) {
      [processObjects addObject:@(objectID)];
    }
  }

  CATapDescription *description = [[CATapDescription alloc] init];
  description.name = @"WonderWhisper meeting system audio";
  description.privateTap = YES;
  description.muteBehavior = CATapUnmuted;
  description.mixdown = YES;
  description.mono = YES;
  if (processIDs.count == 0) {
    AudioObjectID ownProcessObject = ProcessObjectID(getpid());
    if (ownProcessObject != kAudioObjectUnknown) {
      [processObjects addObject:@(ownProcessObject)];
    }
    description.exclusive = YES;
  } else {
    if (processObjects.count == 0) {
      if (error != nullptr) {
        *error = [NSError errorWithDomain:HWSystemAudioTapErrorDomain
                                     code:-1
                                 userInfo:@{
          NSLocalizedDescriptionKey:
            @"The meeting application is not producing a Core Audio process yet."
        }];
      }
      return NO;
    }
    description.exclusive = NO;
  }
  description.processes = processObjects;

  OSStatus status = AudioHardwareCreateProcessTap(description, tapID);
  return status == kAudioHardwareNoError
    || Fail(error, status, @"Creating the system audio tap");
}

- (BOOL)createDeviceForTap:(AudioObjectID)tapID
                  deviceID:(AudioObjectID *)deviceID
                     error:(NSError **)error {
  AudioObjectPropertyAddress uidAddress = PropertyAddress(kAudioTapPropertyUID);
  CFStringRef tapUID = nullptr;
  UInt32 uidSize = sizeof(tapUID);
  OSStatus status = AudioObjectGetPropertyData(
    tapID,
    &uidAddress,
    0,
    nullptr,
    &uidSize,
    &tapUID
  );
  if (status != kAudioHardwareNoError || tapUID == nullptr) {
    return Fail(error, status, @"Reading the system audio tap identifier");
  }
  NSArray<NSString *> *tapUIDs = @[CFBridgingRelease(tapUID)];

  NSDictionary *aggregateDescription = @{
    @kAudioAggregateDeviceNameKey: @"WonderWhisper meeting audio",
    @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
    @kAudioAggregateDeviceIsPrivateKey: @YES
  };
  AudioObjectID createdDevice = kAudioObjectUnknown;
  status = AudioHardwareCreateAggregateDevice(
    (__bridge CFDictionaryRef)aggregateDescription,
    &createdDevice
  );
  if (status != kAudioHardwareNoError) {
    return Fail(error, status, @"Creating the system audio input device");
  }

  AudioObjectPropertyAddress tapListAddress =
    PropertyAddress(kAudioAggregateDevicePropertyTapList);
  CFArrayRef tapList = (__bridge CFArrayRef)tapUIDs;
  status = AudioObjectSetPropertyData(
    createdDevice,
    &tapListAddress,
    0,
    nullptr,
    sizeof(tapList),
    &tapList
  );
  if (status != kAudioHardwareNoError) {
    AudioHardwareDestroyAggregateDevice(createdDevice);
    return Fail(error, status, @"Connecting the system audio tap");
  }
  *deviceID = createdDevice;
  return YES;
}

- (BOOL)deviceHasInputStream:(AudioObjectID)deviceID {
  AudioObjectPropertyAddress streamsAddress = PropertyAddress(kAudioDevicePropertyStreams);
  UInt32 streamsSize = 0;
  OSStatus status = AudioObjectGetPropertyDataSize(
    deviceID,
    &streamsAddress,
    0,
    nullptr,
    &streamsSize
  );
  if (status != kAudioHardwareNoError || streamsSize < sizeof(AudioObjectID)) {
    return NO;
  }

  std::vector<AudioObjectID> streams(streamsSize / sizeof(AudioObjectID));
  status = AudioObjectGetPropertyData(
    deviceID,
    &streamsAddress,
    0,
    nullptr,
    &streamsSize,
    streams.data()
  );
  if (status != kAudioHardwareNoError) {
    return NO;
  }

  for (AudioObjectID streamID : streams) {
    AudioObjectPropertyAddress directionAddress = PropertyAddress(kAudioStreamPropertyDirection);
    UInt32 direction = 0;
    UInt32 directionSize = sizeof(direction);
    status = AudioObjectGetPropertyData(
      streamID,
      &directionAddress,
      0,
      nullptr,
      &directionSize,
      &direction
    );
    if (status == kAudioHardwareNoError && direction != 0) {
      return YES;
    }
  }
  return NO;
}

- (OSStatus)readFormat:(AudioStreamBasicDescription *)format ofTap:(AudioObjectID)tapID {
  AudioObjectPropertyAddress address = PropertyAddress(kAudioTapPropertyFormat);
  UInt32 size = sizeof(*format);
  return AudioObjectGetPropertyData(tapID, &address, 0, nullptr, &size, format);
}

- (OSStatus)addListener:(AudioObjectPropertyListenerBlock)listener
            forProperty:(AudioObjectPropertySelector)property
               ofObject:(AudioObjectID)objectID
                  queue:(dispatch_queue_t)queue {
  AudioObjectPropertyAddress address = PropertyAddress(property);
  return AudioObjectAddPropertyListenerBlock(objectID, &address, queue, listener);
}

- (void)removeListener:(AudioObjectPropertyListenerBlock)listener
           forProperty:(AudioObjectPropertySelector)property
              ofObject:(AudioObjectID)objectID
                 queue:(dispatch_queue_t)queue {
  AudioObjectPropertyAddress address = PropertyAddress(property);
  AudioObjectRemovePropertyListenerBlock(objectID, &address, queue, listener);
}

- (OSStatus)createIOProcID:(AudioDeviceIOProcID *)ioProcID
                  onDevice:(AudioObjectID)deviceID
                      ring:(HWSystemTapRing *)ring {
  return AudioDeviceCreateIOProcID(deviceID, HWSystemTapRingIOProc, ring, ioProcID);
}

- (OSStatus)startIOProcID:(AudioDeviceIOProcID)ioProcID onDevice:(AudioObjectID)deviceID {
  return AudioDeviceStart(deviceID, ioProcID);
}

- (void)stopIOProcID:(AudioDeviceIOProcID)ioProcID onDevice:(AudioObjectID)deviceID {
  AudioDeviceStop(deviceID, ioProcID);
}

- (OSStatus)destroyIOProcID:(AudioDeviceIOProcID)ioProcID onDevice:(AudioObjectID)deviceID {
  return AudioDeviceDestroyIOProcID(deviceID, ioProcID);
}

- (void)destroyDevice:(AudioObjectID)deviceID {
  AudioHardwareDestroyAggregateDevice(deviceID);
}

- (void)destroyTap:(AudioObjectID)tapID {
  AudioHardwareDestroyProcessTap(tapID);
}

@end
