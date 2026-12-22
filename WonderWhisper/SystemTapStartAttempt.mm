#import "SystemTapStartAttempt.h"

#import <chrono>
#import <condition_variable>
#import <mutex>

@implementation HWSystemTapStartAttempt {
  std::mutex _mutex;
  std::condition_variable _changed;
  BOOL _cancelled;
  NSUInteger _wakes;
}

- (BOOL)isCancelled {
  std::lock_guard lock(_mutex);
  return _cancelled;
}

- (NSUInteger)wakeCount {
  std::lock_guard lock(_mutex);
  return _wakes;
}

- (void)cancel {
  std::lock_guard lock(_mutex);
  _cancelled = YES;
  _changed.notify_all();
}

- (void)wake {
  std::lock_guard lock(_mutex);
  ++_wakes;
  _changed.notify_all();
}

- (void)waitForWakeAfter:(NSUInteger)wakeCount timeout:(NSTimeInterval)timeout {
  std::unique_lock lock(_mutex);
  _changed.wait_for(lock, std::chrono::duration<double>(timeout), [&] {
    return _cancelled || _wakes != wakeCount;
  });
}

- (void)pauseFor:(NSTimeInterval)duration {
  std::unique_lock lock(_mutex);
  _changed.wait_for(lock, std::chrono::duration<double>(duration), [&] { return _cancelled; });
}

@end
