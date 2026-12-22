#include "SystemTapRing.h"

#include <CoreAudio/HostTime.h>

#include <algorithm>
#include <atomic>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstring>
#include <memory>
#include <new>
#include <thread>

// This file is plain C++ so that nothing on the IO thread can touch Objective-C. The compiler
// also checks every HW_REALTIME function: one that could allocate, lock, throw or call something
// it cannot see into is a build error.
#if defined(__has_warning)
#if __has_warning("-Wfunction-effects")
#pragma clang diagnostic error "-Wfunction-effects"
#define HW_REALTIME noexcept [[clang::nonblocking]]
#endif
#endif
#ifndef HW_REALTIME
#define HW_REALTIME noexcept
#endif

namespace {

using Counter = std::atomic<uint64_t>;
static_assert(Counter::is_always_lock_free);
static_assert(std::atomic<bool>::is_always_lock_free);

/// Keeps what each thread writes on its own cache lines.
constexpr size_t kCacheLine = 128;
/// A packet this close to its expected time follows on from the one before.
constexpr double kContiguousSeconds = 0.001;

struct Packet {
  /// Position of the first frame, counted since the ring was made.
  uint64_t firstFrame;
  uint64_t hostTime;
  /// Everything dropped before this packet since the ring was made.
  HWSystemTapLoss lostSoFar;
  uint32_t frames;
};

enum class Shape { empty, malformed, unusable, usable };

struct Layout {
  Shape shape;
  /// Known for `unusable` and `usable`.
  uint64_t frames;
  uint32_t channels;
};

/// Reads the shape of interleaved, planar or mixed Float32 buffers. All must hold the same number
/// of whole frames.
Layout ReadLayout(const AudioBufferList *input) HW_REALTIME {
  if (input == nullptr || input->mNumberBuffers == 0) { return {Shape::empty, 0, 0}; }
  if (input->mNumberBuffers > HWSystemTapMaximumChannels) { return {Shape::malformed, 0, 0}; }
  uint64_t frames = 0;
  uint64_t channels = 0;
  bool hasData = true;
  for (UInt32 index = 0; index < input->mNumberBuffers; ++index) {
    const AudioBuffer &buffer = input->mBuffers[index];
    const uint64_t frameBytes = uint64_t(buffer.mNumberChannels) * sizeof(Float32);
    if (frameBytes == 0 || buffer.mDataByteSize % frameBytes != 0) {
      return {Shape::malformed, 0, 0};
    }
    const uint64_t bufferFrames = buffer.mDataByteSize / frameBytes;
    if (index > 0 && bufferFrames != frames) { return {Shape::malformed, 0, 0}; }
    frames = bufferFrames;
    channels += buffer.mNumberChannels;
    hasData = hasData && buffer.mData != nullptr;
  }
  if (frames == 0) { return {Shape::empty, 0, 0}; }
  if (!hasData || channels > HWSystemTapMaximumChannels || frames > HWSystemTapMaximumSliceFrames) {
    return {Shape::unusable, frames, 0};
  }
  return {Shape::usable, frames, uint32_t(channels)};
}

/// Averages all channels of `count` frames from `offset` into `output`.
void MixDown(
  const AudioBufferList *input,
  uint32_t channels,
  size_t offset,
  size_t count,
  float *output
) HW_REALTIME {
  if (channels == 1) {
    std::memcpy(
      output, static_cast<const float *>(input->mBuffers[0].mData) + offset, count * sizeof(float)
    );
    return;
  }
  std::memset(output, 0, count * sizeof(float));
  for (UInt32 index = 0; index < input->mNumberBuffers; ++index) {
    const AudioBuffer &buffer = input->mBuffers[index];
    const size_t stride = buffer.mNumberChannels;
    const float *frame = static_cast<const float *>(buffer.mData) + offset * stride;
    for (size_t position = 0; position < count; ++position, frame += stride) {
      for (size_t channel = 0; channel < stride; ++channel) { output[position] += frame[channel]; }
    }
  }
  const float scale = 1.0f / float(channels);
  for (size_t position = 0; position < count; ++position) { output[position] *= scale; }
}

uint64_t HostTime(const AudioTimeStamp *time) HW_REALTIME {
  const bool isValid = time != nullptr && (time->mFlags & kAudioTimeStampHostTimeValid) != 0;
  return isValid ? time->mHostTime : 0;
}

}  // namespace

struct HWSystemTapRing {
  HWSystemTapRing(double sampleRate, uint32_t frameCapacity, uint32_t packetCapacity)
    : sampleRate(sampleRate),
      hostTicksPerSecond(AudioGetHostClockFrequency()),
      frameCapacity(std::bit_ceil(frameCapacity)),
      packetCapacity(std::bit_ceil(packetCapacity)),
      // Zeroed, so every page is touched before the IO thread needs it.
      audio(new (std::nothrow) float[this->frameCapacity]()),
      packets(new (std::nothrow) Packet[this->packetCapacity]()) {}

  const double sampleRate;
  const double hostTicksPerSecond;
  const uint64_t frameCapacity;
  const uint64_t packetCapacity;
  const std::unique_ptr<float[]> audio;
  const std::unique_ptr<Packet[]> packets;

  /// Packets ever written. The release store publishes a packet and its audio together.
  alignas(kCacheLine) Counter written{0};
  /// Written by the IO thread only: frames ever written.
  uint64_t writtenFrames = 0;
  Counter lostPackets{0};
  Counter lostFrames{0};
  std::atomic<bool> isWriting{false};

  /// Packets ever read. The release store hands a packet and its audio back together.
  alignas(kCacheLine) Counter read{0};
  /// Written by the reader only: losses already reported.
  HWSystemTapLoss reported{0, 0};

  alignas(kCacheLine) std::atomic<bool> isClosed{false};

  Packet &packet(uint64_t index) const HW_REALTIME { return packets[index & (packetCapacity - 1)]; }

  void drop(uint64_t frames) HW_REALTIME {
    lostFrames.fetch_add(frames, std::memory_order_relaxed);
    lostPackets.fetch_add(1, std::memory_order_relaxed);
  }

  /// IO thread. Stores a whole packet or drops it; never touches audio that is still unread.
  void write(const AudioBufferList *input, uint64_t hostTime) HW_REALTIME {
    const Layout layout = ReadLayout(input);
    if (layout.shape == Shape::empty) { return; }
    if (layout.shape != Shape::usable) { return drop(layout.frames); }

    const uint64_t next = written.load(std::memory_order_relaxed);
    const uint64_t oldest = read.load(std::memory_order_acquire);
    if (next - oldest == packetCapacity) { return drop(layout.frames); }
    // Only this thread writes packets, so it can look up where the unread audio begins.
    const uint64_t unread = next == oldest ? 0 : writtenFrames - packet(oldest).firstFrame;
    if (layout.frames > frameCapacity - unread) { return drop(layout.frames); }

    const size_t start = writtenFrames & (frameCapacity - 1);
    const size_t head = std::min(layout.frames, frameCapacity - start);
    MixDown(input, layout.channels, 0, head, &audio[start]);
    if (head < layout.frames) {
      MixDown(input, layout.channels, head, layout.frames - head, &audio[0]);
    }
    packet(next) = {
      writtenFrames,
      hostTime,
      {lostPackets.load(std::memory_order_relaxed), lostFrames.load(std::memory_order_relaxed)},
      uint32_t(layout.frames)
    };
    writtenFrames += layout.frames;
    written.store(next + 1, std::memory_order_release);
  }

  /// The whole callback. Core Audio runs one IOProc on one thread at a time; should that ever not
  /// hold, the second caller leaves the ring alone. Sequential consistency pairs this with
  /// HWSystemTapRingClose: either this sees the ring closed, or the closer sees it writing.
  void receive(
    const AudioBufferList *input,
    const AudioTimeStamp *inputTime,
    const AudioTimeStamp *now
  ) HW_REALTIME {
    if (isWriting.exchange(true)) { return drop(0); }
    if (!isClosed.load()) {
      const uint64_t hostTime = HostTime(inputTime);
      write(input, hostTime != 0 ? hostTime : HostTime(now));
    }
    isWriting.store(false);
  }

  /// Whether `packet` belongs to a batch that began with `first` and holds `frames` so far.
  bool continues(const Packet &first, uint32_t frames, const Packet &packet) const {
    if (packet.lostSoFar.packets != first.lostSoFar.packets) { return false; }
    if (packet.hostTime == 0) { return true; }
    if (first.hostTime == 0) { return false; }
    // Unsigned subtraction, then signed: a clock that steps back gives a negative time.
    const double elapsed =
      double(int64_t(packet.hostTime - first.hostTime)) / hostTicksPerSecond;
    return std::abs(elapsed - frames / sampleRate) <= kContiguousSeconds;
  }

  HWSystemTapLoss report(const HWSystemTapLoss &total) {
    const HWSystemTapLoss loss = {
      total.packets - reported.packets, total.frames - reported.frames
    };
    reported = total;
    return loss;
  }
};

HWSystemTapRing *HWSystemTapRingCreate(
  double sampleRate,
  uint32_t frameCapacity,
  uint32_t packetCapacity
) {
  const bool isSupported = sampleRate > 0 && sampleRate <= double(HWSystemTapMaximumSampleRate);
  if (!isSupported || frameCapacity == 0 || packetCapacity == 0) { return nullptr; }
  auto *ring = new (std::nothrow) HWSystemTapRing(sampleRate, frameCapacity, packetCapacity);
  if (ring != nullptr && (ring->audio == nullptr || ring->packets == nullptr)) {
    delete ring;
    return nullptr;
  }
  return ring;
}

void HWSystemTapRingDestroy(HWSystemTapRing *ring) { delete ring; }

OSStatus HWSystemTapRingIOProc(
  AudioObjectID,
  const AudioTimeStamp *now,
  const AudioBufferList *inputData,
  const AudioTimeStamp *inputTime,
  AudioBufferList *,
  const AudioTimeStamp *,
  void *clientData
) {
  static_cast<HWSystemTapRing *>(clientData)->receive(inputData, inputTime, now);
  return kAudioHardwareNoError;
}

bool HWSystemTapRingClose(HWSystemTapRing *ring, double timeoutSeconds) {
  ring->isClosed.store(true);
  const auto deadline =
    std::chrono::steady_clock::now() + std::chrono::duration<double>(timeoutSeconds);
  while (ring->isWriting.load()) {
    if (std::chrono::steady_clock::now() >= deadline) { return false; }
    std::this_thread::sleep_for(std::chrono::microseconds(100));
  }
  return true;
}

bool HWSystemTapRingRead(
  HWSystemTapRing *ring,
  float *samples,
  uint32_t capacity,
  HWSystemTapBatch *batch
) {
  uint64_t next = ring->read.load(std::memory_order_relaxed);
  const uint64_t end = ring->written.load(std::memory_order_acquire);
  if (next == end || capacity < HWSystemTapMaximumSliceFrames) { return false; }

  const Packet &first = ring->packet(next);
  uint32_t frames = 0;
  for (; next != end; ++next) {
    const Packet &packet = ring->packet(next);
    if (packet.frames > capacity - frames) { break; }
    if (frames > 0 && !ring->continues(first, frames, packet)) { break; }
    const size_t start = packet.firstFrame & (ring->frameCapacity - 1);
    const size_t head = std::min<uint64_t>(packet.frames, ring->frameCapacity - start);
    std::memcpy(samples + frames, &ring->audio[start], head * sizeof(float));
    std::memcpy(samples + frames + head, &ring->audio[0], (packet.frames - head) * sizeof(float));
    frames += packet.frames;
  }
  *batch = {frames, first.hostTime, ring->report(first.lostSoFar)};
  ring->read.store(next, std::memory_order_release);
  return true;
}

HWSystemTapLoss HWSystemTapRingTakeTrailingLoss(HWSystemTapRing *ring) {
  return ring->report({ring->lostPackets.load(), ring->lostFrames.load()});
}
