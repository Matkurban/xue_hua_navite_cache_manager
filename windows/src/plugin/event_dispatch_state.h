#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_PLUGIN_EVENT_DISPATCH_STATE_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_PLUGIN_EVENT_DISPATCH_STATE_H_

#include <memory>
#include <mutex>

#include "../../messages.g.h"

namespace xue_hua_navite_cache_manager {

/// 平台线程回调与进度派发存活守卫状态 / Lifecycle guard for platform-thread callbacks and progress dispatch.
struct EventDispatchState {
  std::mutex mu;
  bool alive = true;
  std::shared_ptr<CacheProgressFlutterApi> flutter_api;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_PLUGIN_EVENT_DISPATCH_STATE_H_
