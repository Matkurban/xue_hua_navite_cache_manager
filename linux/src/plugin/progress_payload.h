#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_PROGRESS_PAYLOAD_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_PROGRESS_PAYLOAD_H_

#include <cstdint>
#include <memory>
#include <string>

#include "../../include/xue_hua_navite_cache_manager/xue_hua_navite_cache_manager_plugin.h"
#include "../../messages.g.h"

namespace xue_hua_cache {

/// 投递到 GLib 主线程派发进度事件的数据载体。
/// Payload marshaled to the GLib main loop for progress event dispatch.
struct ProgressPayload {
  std::shared_ptr<XueHuaNaviteCacheManagerPlugin> self;
  std::string key;
  std::string url;
  XueHuaCacheWireCacheTransferState state =
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_STARTED;
  std::string file_path;
  std::string error;
  int64_t bytes = 0;
  int64_t total = 0;
  int64_t speed_bps = 0;
  int64_t active_threads = 0;
  int64_t completed_chunks = 0;
  int64_t total_chunks = 0;
  bool is_chunked = false;
  bool is_resumed = false;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_PROGRESS_PAYLOAD_H_
