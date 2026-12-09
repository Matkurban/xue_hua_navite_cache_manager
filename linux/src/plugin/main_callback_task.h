#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_MAIN_CALLBACK_TASK_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_MAIN_CALLBACK_TASK_H_

#include <functional>
#include <memory>

#include "../../include/xue_hua_navite_cache_manager/xue_hua_navite_cache_manager_plugin.h"
#include "../../messages.g.h"

namespace xue_hua_cache {

/// 切回 GLib 主线程执行 Pigeon 响应回调的任务对象。
/// Main-loop task wrapper invoking a Pigeon response callback safely on the
/// GLib main thread.
struct MainCallbackTask {
  std::shared_ptr<XueHuaNaviteCacheManagerPlugin> self;
  std::shared_ptr<XueHuaCacheCacheHostApiResponseHandle> handle;
  std::function<void()> callback;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_MAIN_CALLBACK_TASK_H_
