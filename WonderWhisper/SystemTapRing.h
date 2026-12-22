#ifndef SystemTapRing_h
#define SystemTapRing_h

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

/// Carries system audio from the Core Audio IO thread to a normal queue without locks.
///
/// One ring serves one run of an IOProc: the sample rate never changes, so audio still queued
/// always keeps the rate it was captured at. The IO thread is the only writer and one serial
/// queue is the only reader. The IO thread mixes each buffer down to mono, stores it with its
/// host time and returns; everything else happens on the reader's side.
typedef struct HWSystemTapRing HWSystemTapRing;

/// Audio the IO thread had to drop. `packets` is above zero for any drop; `frames` counts every
/// dropped frame, except in a buffer so malformed that its length is unknown.
typedef struct {
  uint64_t packets;
  uint64_t frames;
} HWSystemTapLoss;

/// Packets that follow on from each other, read as one.
typedef struct {
  uint32_t frames;
  /// Host time of the first frame, or 0 when Core Audio gave none.
  uint64_t hostTime;
  /// What was dropped just before the first frame.
  HWSystemTapLoss lossBefore;
} HWSystemTapBatch;

enum {
  /// The largest buffer the ring accepts, and the least room a reader must offer.
  HWSystemTapMaximumSliceFrames = 16384,
  HWSystemTapMaximumChannels = 32,
  HWSystemTapMaximumSampleRate = 384000,
  /// Half a second at the highest rate plus the largest buffer (208,384), rounded up.
  HWSystemTapFrameCapacity = 262144,
  /// Half a second at the highest rate in 16-frame buffers (12,000), rounded up.
  HWSystemTapPacketCapacity = 16384
};

/// Allocates and touches all storage up front. Capacities are rounded up to a power of two.
/// NULL when the rate is not supported or memory ran out.
HWSystemTapRing *_Nullable HWSystemTapRingCreate(
  double sampleRate,
  uint32_t frameCapacity,
  uint32_t packetCapacity
);

/// Call only when no callback can run any more: after a successful HWSystemTapRingClose and
/// once Core Audio has forgotten the IOProc.
void HWSystemTapRingDestroy(HWSystemTapRing *ring);

/// The IOProc. `clientData` is the ring.
OSStatus HWSystemTapRingIOProc(
  AudioObjectID device,
  const AudioTimeStamp *now,
  const AudioBufferList *inputData,
  const AudioTimeStamp *inputTime,
  AudioBufferList *outputData,
  const AudioTimeStamp *outputTime,
  void *_Nullable clientData
);

/// Refuses all further audio, then waits for a callback still running. False when it did not
/// return in time. Not for the IO thread.
bool HWSystemTapRingClose(HWSystemTapRing *ring, double timeoutSeconds);

/// Reader: copies out the next batch. A batch ends before a loss, before a packet whose time does
/// not follow on, or when `samples` is full. False when nothing is waiting, which only means that
/// no audio has arrived yet.
bool HWSystemTapRingRead(
  HWSystemTapRing *ring,
  float *samples,
  uint32_t capacity,
  HWSystemTapBatch *batch
);

/// Reader: what was dropped after the last packet. Call once the ring is closed and read empty.
HWSystemTapLoss HWSystemTapRingTakeTrailingLoss(HWSystemTapRing *ring);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif
