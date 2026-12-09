#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_SCOPED_CONNECTION_PERMIT_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_SCOPED_CONNECTION_PERMIT_H_

#include "connection_permit_limiter.h"

namespace xue_hua_navite_cache_manager {

/// 连接许可池 RAII 守卫，确保任意早退或异常路径均归还许可。
///
/// RAII guard for `ConnectionPermitLimiter` ensuring permits are never leaked.
struct ScopedConnectionPermit {
  ConnectionPermitLimiter* limiter = nullptr;
  bool held = false;

  ScopedConnectionPermit() = default;
  explicit ScopedConnectionPermit(ConnectionPermitLimiter* l, bool acquired)
      : limiter(l), held(acquired) {}
  ScopedConnectionPermit(const ScopedConnectionPermit&) = delete;
  ScopedConnectionPermit& operator=(const ScopedConnectionPermit&) = delete;

  void ReleaseNow() {
    if (held && limiter != nullptr) {
      held = false;
      limiter->Release();
    }
  }

  ~ScopedConnectionPermit() { ReleaseNow(); }
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_SCOPED_CONNECTION_PERMIT_H_
