#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CONNECTION_SEMAPHORE_GUARD_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CONNECTION_SEMAPHORE_GUARD_H_

#include "connection_semaphore.h"

namespace xue_hua_cache {

/// RAII 作用域守卫，析构时自动归还全局连接信号量许可。
/// RAII scope guard automatically releasing a global connection semaphore permit.
struct ConnectionSemaphoreGuard {
  ~ConnectionSemaphoreGuard() { GetConnectionSemaphore().Release(); }
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CONNECTION_SEMAPHORE_GUARD_H_
