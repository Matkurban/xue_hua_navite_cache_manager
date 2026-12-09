import Foundation

/// 滑动窗口 EWMA 下载速率平滑计算器。
///
/// Sliding-window EWMA real-time download speed tracker.
internal final class SpeedTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var lastBytes: Int64
  private var lastSampleMs: Int64
  private var ewmaSpeed: Double = 0.0

  init(initialBytes: Int64) {
    self.lastBytes = initialBytes
    self.lastSampleMs = Int64(Date().timeIntervalSince1970 * 1000)
  }

  /// 采样当前累计字节数并返回平滑速率（字节/秒）/ Samples cumulative bytes and returns smoothed bytes/sec.
  func sample(currentBytes: Int64) -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let dt = now - lastSampleMs
    if dt >= 250 {
      let delta = max(0, currentBytes - lastBytes)
      let instant = Double(delta) * 1000.0 / Double(dt)
      ewmaSpeed = ewmaSpeed <= 0 ? instant : (ewmaSpeed * 0.65 + instant * 0.35)
      lastBytes = currentBytes
      lastSampleMs = now
    }
    return max(0, Int64(ewmaSpeed))
  }
}
