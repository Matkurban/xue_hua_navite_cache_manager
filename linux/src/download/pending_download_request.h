#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_PENDING_DOWNLOAD_REQUEST_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_PENDING_DOWNLOAD_REQUEST_H_

#include <cstdint>
#include <functional>
#include <string>

#include "../../messages.g.h"
#include "../model/download_outcome.h"
#include "../model/download_request.h"

namespace xue_hua_cache {

/// 进度事件派发回调签名（由插件层注入以切回 GLib 主线程通过 Pigeon 上报）。
/// Progress event emitter callback injected by the plugin to dispatch onto the
/// GLib main loop via Pigeon.
using ProgressEmitter = std::function<void(
    const std::string& key,
    const std::string& url,
    XueHuaCacheWireCacheTransferState state,
    int64_t bytes,
    int64_t total,
    const std::string& file_path,
    const std::string& error,
    int64_t speed_bps,
    int64_t active_threads,
    int64_t completed_chunks,
    int64_t total_chunks,
    bool is_chunked,
    bool is_resumed)>;

/// 等待旧任务停止后重新调度的排队请求项。
/// Queued request waiting for a stopping in-flight download to unwind.
struct PendingDownloadRequest {
  DownloadRequest request;
  ProgressEmitter progress_emitter;
  std::function<void(const DownloadOutcome&)> callback;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_PENDING_DOWNLOAD_REQUEST_H_
