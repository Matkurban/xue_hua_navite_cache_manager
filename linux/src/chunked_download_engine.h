#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CHUNKED_DOWNLOAD_ENGINE_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CHUNKED_DOWNLOAD_ENGINE_H_

#include <functional>
#include <set>
#include <string>

#include "cache_types.h"

namespace xue_hua_cache {

/// 返回当前所有进行中下载任务的规范缓存键集合（用于避免清理活跃断点文件）。
/// Returns the set of canonical cache keys for all currently in-flight
/// downloads (used to avoid deleting active partial files).
std::set<std::string> GetActiveDownloadKeys();

/// 调度一次带并发去重的下载任务：若命中新鲜缓存直接回调；若同键已有进行中任务则合并等待。
/// Schedules a deduplicated download: immediately invokes `callback` on fresh
/// cache hit or coalesces into an existing in-flight download for the same key.
void ScheduleDownload(const DownloadRequest& request,
                      ProgressEmitter progress_emitter,
                      std::function<void(const DownloadOutcome&)> callback);

/// 取消指定键或 URL 的进行中下载任务；可选删除对应断点文件。
/// Cancels an in-flight download for `key_or_url`, optionally removing partial
/// checkpoint files.
bool CancelInFlightDownload(const std::string& key_or_url, bool delete_partial);

/// 暂停指定键或 URL 的进行中下载任务并保留磁盘断点。
/// Pauses an in-flight download for `key_or_url` while preserving its disk
/// checkpoint.
bool PauseInFlightDownload(const std::string& key_or_url);

/// 中止全部进行中的下载任务（通常在插件销毁或应用退出时调用）。
/// Aborts all currently active downloads during plugin disposal or teardown.
void AbortAllInFlightDownloads();

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CHUNKED_DOWNLOAD_ENGINE_H_
