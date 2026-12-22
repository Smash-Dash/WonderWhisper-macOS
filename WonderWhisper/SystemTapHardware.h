#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>

#import "SystemTapRing.h"

NS_ASSUME_NONNULL_BEGIN

/// The Core Audio calls behind the system audio tap, so tests can use a fake device.
@protocol HWSystemTapHardware <NSObject>

/// Creates the tap. No process IDs means all system audio except WonderWhisper's own.
- (BOOL)createTapForProcessIDs:(NSArray<NSNumber *> *)processIDs
                         tapID:(AudioObjectID *)tapID
                         error:(NSError **)error;
/// Creates the private aggregate device the tap is read through.
- (BOOL)createDeviceForTap:(AudioObjectID)tapID
                  deviceID:(AudioObjectID *)deviceID
                     error:(NSError **)error;
- (BOOL)deviceHasInputStream:(AudioObjectID)deviceID;
- (OSStatus)readFormat:(AudioStreamBasicDescription *)format ofTap:(AudioObjectID)tapID;

- (OSStatus)addListener:(AudioObjectPropertyListenerBlock)listener
            forProperty:(AudioObjectPropertySelector)property
               ofObject:(AudioObjectID)objectID
                  queue:(dispatch_queue_t)queue;
- (void)removeListener:(AudioObjectPropertyListenerBlock)listener
           forProperty:(AudioObjectPropertySelector)property
              ofObject:(AudioObjectID)objectID
                 queue:(dispatch_queue_t)queue;

/// Registers HWSystemTapRingIOProc with `ring` as its client data.
- (OSStatus)createIOProcID:(AudioDeviceIOProcID _Nullable *_Nonnull)ioProcID
                  onDevice:(AudioObjectID)deviceID
                      ring:(HWSystemTapRing *)ring;
- (OSStatus)startIOProcID:(AudioDeviceIOProcID)ioProcID onDevice:(AudioObjectID)deviceID;
- (void)stopIOProcID:(AudioDeviceIOProcID)ioProcID onDevice:(AudioObjectID)deviceID;
- (OSStatus)destroyIOProcID:(AudioDeviceIOProcID)ioProcID onDevice:(AudioObjectID)deviceID;
- (void)destroyDevice:(AudioObjectID)deviceID;
- (void)destroyTap:(AudioObjectID)tapID;

@end

@interface HWCoreAudioTapHardware : NSObject <HWSystemTapHardware>
@end

FOUNDATION_EXPORT NSErrorDomain const HWSystemAudioTapErrorDomain;

/// "<operation> failed (<status>)."
FOUNDATION_EXPORT NSError *HWSystemTapStatusError(OSStatus status, NSString *operation);

NS_ASSUME_NONNULL_END
