import Foundation

/// 连接许可池等待队列条目 / Waiter item queued inside `ConnectionPermitPool`.
internal struct ConnectionPermitWaiter {
  let key: String
  let callback: (Bool) -> Void
}
