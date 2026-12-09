import Foundation

/// 等待旧下载停止完成后启动或随引擎关闭取消的排队项。
///
/// Queued follow-up download item waiting for a stopping in-flight download to finish.
internal struct PendingAfterStopItem {
  let start: () -> Void
  let cancel: (Error) -> Void
}
