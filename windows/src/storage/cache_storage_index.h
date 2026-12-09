#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_STORAGE_CACHE_STORAGE_INDEX_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_STORAGE_CACHE_STORAGE_INDEX_H_

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "../../messages.g.h"
#include "../config/cache_config.h"
#include "../model/cache_record.h"
#include "../model/partial_download_meta.h"

namespace xue_hua_navite_cache_manager {

/// Windows 磁盘缓存索引、配额淘汰、防抖持久化与 `.partial` 断点文件存储管理器。
///
/// Manages the Windows disk cache index, quota eviction, debounced persistence, and
/// `.partial`/`.partial.meta` checkpoint lifecycle (including orphan file cleanup).
class CacheStorageIndex {
 public:
  using ActiveKeyChecker = std::function<bool(const std::string&)>;

  explicit CacheStorageIndex(ActiveKeyChecker is_key_active);
  ~CacheStorageIndex();

  CacheStorageIndex(const CacheStorageIndex&) = delete;
  CacheStorageIndex& operator=(const CacheStorageIndex&) = delete;

  /// 获取当前配置快照 / Returns a thread-safe snapshot of the current configuration.
  CacheConfig GetConfig() const;

  /// 更新配置并返回子目录与并发变更信息 / Applies new wire config and handles subdirectory switches.
  void ApplyConfig(const WireCacheManagerConfig& wire,
                   int* out_max_concurrent_downloads,
                   int* out_max_total_connections);

  std::string ResolveCacheRootPath(const std::string& subdirectory) const;
  std::string GetCacheRootDir(bool create_if_missing = true) const;
  std::string GetIndexFilePath(const std::string& subdirectory = "") const;
  std::string GetPartialFilePath(const std::string& key) const;
  std::string GetPartialMetaFilePath(const std::string& key) const;

  /// 原子写入 `<key>.partial.meta` 断点元数据 / Atomically writes `<key>.partial.meta`.
  bool WritePartialMetaAtomic(const PartialDownloadMeta& meta) const;

  /// 读取并解析 `<key>.partial.meta` / Reads and parses `<key>.partial.meta`.
  std::optional<PartialDownloadMeta> ReadPartialMeta(
      const std::string& key) const;

  /// 删除指定缓存键的 `.partial`、`.partial.meta` 与 `.partial.meta.tmp` / Deletes all partial files for [key].
  void DeletePartialFiles(const std::string& key) const;

  /// 清理过期断点以及无对应 `.meta` 的非活跃孤立 `.partial`/`.partial.meta.tmp` 文件。
  ///
  /// Cleans up expired checkpoints and orphaned non-active `.partial` / `.partial.meta.tmp` files.
  int CleanupExpiredPartialFiles();

  /// 列出磁盘上所有有效未完成断点记录 / Lists all valid incomplete checkpoints sorted by updatedAtMs desc.
  std::vector<PartialDownloadMeta> ListIncompleteDownloads();

  /// 清理所有非活跃未完成断点文件（含孤立 `.partial` 与 `.partial.meta.tmp`）/ Clears all non-active partial files.
  int64_t ClearIncompleteDownloads();

  void EnsureIndexLoaded();
  std::string ResolveKey(const std::string& key_or_url,
                         const std::string& custom_key = "");

  bool TryServeFreshCache(const std::string& key,
                          const std::string& tag,
                          bool pinned,
                          int64_t start_ms,
                          WireCacheFetchResult* out_result);

  bool LookupExistingOrRecordMiss(const std::string& key,
                                  bool force_refresh,
                                  const std::string& tag,
                                  bool pinned,
                                  int64_t start_ms,
                                  WireCacheFetchResult* out_fresh_hit,
                                  CacheRecord* out_existing);

  /// 304 响应后刷新缓存条目；若底层磁盘文件已丢失则清理幽灵记录并返回 `std::nullopt`。
  ///
  /// Refreshes an entry after HTTP 304; removes ghost record and returns `std::nullopt` if file is missing.
  std::optional<WireCacheEntry> UpdateAfter304(const std::string& key,
                                               const CacheRecord& existing,
                                               int64_t now,
                                               int64_t ttl_sec,
                                               const std::string& new_etag,
                                               const std::string& new_last_mod,
                                               const std::string& tag,
                                               bool pinned);

  WireCacheEntry PutRecord(const CacheRecord& record, bool auto_trim);
  std::optional<WireCacheEntry> GetFileFromCache(const std::string& key,
                                                 bool ignore_expired);
  std::string GetReadableFilePath(const std::string& key, bool ignore_expired);
  bool ContainsKey(const std::string& key, bool ignore_expired);
  bool SetPinned(const std::string& key, bool pinned);
  bool RemoveFile(const std::string& key);
  int64_t RemoveByTag(const std::string& tag);
  int64_t RemoveExpired();
  int64_t TrimToSize(int64_t max_bytes);
  int64_t ClearAll(bool include_pinned);
  std::vector<CacheRecord> ListEntries(const std::optional<std::string>& tag,
                                       bool include_expired);
  WireCacheStats GetStats();

  void FlushIndexSnapshot(const std::string& override_subdir = "");

 private:
  void ScheduleIndexFlush();
  void IndexFlushLoop();
  int RemoveExpiredLocked(const std::string& protected_key = "");
  int EnforceQuotaLocked(int64_t target_max_bytes,
                         int max_entries,
                         const std::string& eviction_policy,
                         const std::string& protected_key);
  std::optional<PartialDownloadMeta> ReadPartialMetaAtPath(
      const std::string& meta_path) const;

  ActiveKeyChecker is_key_active_;
  mutable std::mutex config_mutex_;
  CacheConfig config_;

  mutable std::mutex index_mutex_;
  mutable std::mutex meta_io_mutex_;
  mutable std::mutex flush_io_mutex_;
  std::map<std::string, CacheRecord> entries_;
  int64_t total_cached_bytes_ = 0;
  int64_t hit_count_ = 0;
  int64_t miss_count_ = 0;
  int64_t eviction_count_ = 0;
  bool index_loaded_ = false;

  std::atomic<bool> index_dirty_{false};
  std::mutex persist_mutex_;
  std::condition_variable persist_cv_;
  std::thread persist_thread_;
  bool persist_stopping_ = false;
  bool persist_scheduled_ = false;
  std::chrono::steady_clock::time_point persist_deadline_{};
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_STORAGE_CACHE_STORAGE_INDEX_H_
