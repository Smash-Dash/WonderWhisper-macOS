#if canImport(MLXLLM)
import MLX
import MLXLMCommon

/// A sliding window cache that can take back its newest entries. MLX's own one writes in a circle,
/// so a wrong guess would already have replaced an entry that is still needed.
final class LocalCleanupWindowCache: KVCache {
  private static let step = 256

  private let window: Int
  private var keys: MLXArray?
  private var values: MLXArray?
  private var held = 0
  private(set) var offset = 0

  var maxSize: Int? { window }
  var isTrimmable: Bool { true }

  init(window: Int) { self.window = window }

  func innerState() -> [MLXArray] { [keys, values].compactMap { $0 } }

  var state: [MLXArray] {
    get { [keys, values].compactMap { $0?[.ellipsis, ..<held, 0...] } }
    set { fatalError("A clean-up window cache is copied, never restored.") }
  }
  var metaState: [String] = [""]

  func update(keys newKeys: MLXArray, values newValues: MLXArray) -> (MLXArray, MLXArray) {
    let count = newKeys.dim(2)
    let end = held + count
    let keys = Self.withRoom(self.keys, held: held, for: newKeys)
    let values = Self.withRoom(self.values, held: held, for: newValues)
    keys[.ellipsis, held..<end, 0...] = newKeys
    values[.ellipsis, held..<end, 0...] = newValues
    (self.keys, self.values) = (keys, values)
    let start = max(0, held - (window - 1))
    held = end
    offset += count
    return (keys[.ellipsis, start..<end, 0...], values[.ellipsis, start..<end, 0...])
  }

  private static func withRoom(_ array: MLXArray?, held: Int, for new: MLXArray) -> MLXArray {
    if let array, held + new.dim(2) <= array.dim(2) { return array }
    let room = (new.dim(2) + step - 1) / step * step
    let empty = MLXArray.zeros([new.dim(0), new.dim(1), room, new.dim(3)], dtype: new.dtype)
    guard let array else { return empty }
    return concatenated([array[.ellipsis, ..<held, 0...], empty], axis: 2)
  }

  @discardableResult
  func trim(_ n: Int) -> Int {
    let count = min(held, n)
    held -= count
    offset -= count
    return count
  }

  func makeMask(
    n: Int, windowSize: Int?, returnArray: Bool
  ) -> MLXFast.ScaledDotProductAttentionMaskMode {
    guard n > 1 else { return .none }
    let before = min(held, window - 1)
    guard returnArray || before + n > window else { return .causal }
    return .array(createCausalMask(n: n, offset: before, windowSize: window))
  }

  /// Older entries than the window can never be read again, so the copy leaves them out.
  func copy() -> any KVCache {
    let new = LocalCleanupWindowCache(window: window)
    let kept = min(held, window)
    new.keys = keys?[.ellipsis, (held - kept)..<held, 0...]
    new.values = values?[.ellipsis, (held - kept)..<held, 0...]
    new.held = kept
    new.offset = offset
    return new
  }
}
#endif
