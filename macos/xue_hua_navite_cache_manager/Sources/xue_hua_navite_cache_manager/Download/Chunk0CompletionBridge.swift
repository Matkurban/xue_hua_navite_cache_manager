import Foundation

/// 首片（Chunk 0）流式完成信号桥接器 / Async completion bridge for Chunk 0 streaming.
internal final class Chunk0CompletionBridge: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = false
  private var error: Error?
  private var continuation: CheckedContinuation<Error?, Never>?

  func finish(error: Error?) {
    lock.lock()
    guard !completed else {
      lock.unlock()
      return
    }
    completed = true
    self.error = error
    let cont = continuation
    continuation = nil
    lock.unlock()
    cont?.resume(returning: error)
  }

  private func registerContinuation(_ cont: CheckedContinuation<Error?, Never>) {
    lock.lock()
    if completed {
      let err = self.error
      lock.unlock()
      cont.resume(returning: err)
    } else {
      continuation = cont
      lock.unlock()
    }
  }

  func wait() async -> Error? {
    return await withCheckedContinuation { cont in
      registerContinuation(cont)
    }
  }
}
