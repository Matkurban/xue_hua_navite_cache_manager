import Foundation

/// iOS 模拟器 `dataTask` 回调单次结算守卫 / Once-only settlement guard for Simulator `dataTask` callbacks.
internal final class SimulatorSettlement: @unchecked Sendable {
  private let lock = NSLock()
  private var settled = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if settled { return false }
    settled = true
    return true
  }
}
