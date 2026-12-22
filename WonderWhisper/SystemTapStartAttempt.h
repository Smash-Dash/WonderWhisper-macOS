#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One request to start the system audio tap. Any thread may cancel it, even before the start
/// begins; it then stays cancelled. While the start waits, the tap's control queue sleeps here.
NS_SWIFT_SENDABLE
@interface HWSystemTapStartAttempt : NSObject

@property(nonatomic, readonly) BOOL isCancelled;
/// How often `wake` was called. Read it before checking for a change, then wait on it.
@property(nonatomic, readonly) NSUInteger wakeCount;

- (void)cancel;
- (void)wake;
/// Sleeps until there was a wake after the first `wakeCount` ones, the attempt is cancelled or
/// time runs out.
- (void)waitForWakeAfter:(NSUInteger)wakeCount timeout:(NSTimeInterval)timeout;
/// Sleeps for `duration`, or until the attempt is cancelled. Wakes do not shorten it.
- (void)pauseFor:(NSTimeInterval)duration;

@end

NS_ASSUME_NONNULL_END
