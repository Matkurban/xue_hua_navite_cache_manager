import Foundation

/// 单个流式 HTTP 任务的回调路由句柄。
///
/// Per-task streaming delegate callback state.
internal final class StreamTaskState {
  let key: String
  let onResponse: (HTTPURLResponse, @escaping (URLSession.ResponseDisposition) -> Void) -> Void
  let onData: (Data) -> Void
  let onComplete: (Error?) -> Void

  init(
    key: String,
    onResponse: @escaping (HTTPURLResponse, @escaping (URLSession.ResponseDisposition) -> Void) -> Void,
    onData: @escaping (Data) -> Void,
    onComplete: @escaping (Error?) -> Void
  ) {
    self.key = key
    self.onResponse = onResponse
    self.onData = onData
    self.onComplete = onComplete
  }
}
