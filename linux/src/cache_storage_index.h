#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_STORAGE_INDEX_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_STORAGE_INDEX_H_

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "cache_types.h"

namespace xue_hua_cache {

/// 读取当前全局配置的线程安全只读快照。
/// Returns a thread-safe immutable snapshot of the current global config.
ConfigSnapshot ReadConfigSnapshot();

/// 更新全局缓存配置并在缓存子目录变更时刷新与重置索引；返回是否需要执行配额裁剪。
/// Updates global cache config, flushes/resets index on subdirectory change,
/// and enforces quota if `auto_trim` is enabled.
void ApplyConfigUpdate(int64_t max_bytes,
                       int max_entries,
                       int64_t default_ttl,
                       const std::string& policy,
                       const std::string& trimmed_subdir,
                       int max_concurrent_downloads,
                       int connect_timeout_ms,
                       int read_timeout_ms,
                       const std::map<std::string, std::string>& default_headers,
                       bool respect_http,
                       bool auto_trim,
                       bool enable_chunked,
                       int chunk_threads,
                       int64_t min_chunked_bytes,
                       int64_t chunk_size_bytes,
                       bool enable_resumable,
                       int max_chunk_retries,
                       int chunk_retry_delay_ms,
                       int64_t incomplete_ttl_sec,
                       int max_total_connections);

/// 根据子目录名解析 `XDG_CACHE_HOME` 下的完整缓存根路径。
/// Resolves the full cache root directory path under `XDG_CACHE_HOME`.
std::string ResolveCacheRootPath(const std::string& subdirectory);

/// 获取当前生效的缓存根目录路径（可选自动创建目录）。
/// Returns the active cache root directory path, optionally creating it.
std::string GetCacheRootDir(bool create_if_missing = true);

/// 获取指定缓存键对应的未完成数据文件路径（`<key>.partial`）。
/// Returns the partial data file path (`<key>.partial`) for `key`.
std::string PartialFilePath(const std::string& root_dir,
                            const std::string& key);

/// 获取指定缓存键对应的断点元数据文件路径（`<key>.partial.meta`）。
/// Returns the checkpoint metadata file path (`<key>.partial.meta`) for `key`.
std::string PartialMetaPath(const std::string& root_dir,
                            const std::string& key);

/// 删除指定缓存键关联的所有断点临时文件（`.partial`、`.partial.meta`、`.partial.meta.tmp`）。
/// Deletes all checkpoint artifacts (`.partial`, `.partial.meta`,
/// `.partial.meta.tmp`) for `key`.
void DeletePartialFiles(const std::string& root_dir, const std::string& key);

/// 以临时文件 + 原子 `rename` 方式持久化断点元数据。
/// Atomically persists a checkpoint metadata file via temp-write + `rename`.
bool SavePartialCheckpoint(const std::string& root_dir,
                           const PartialCheckpoint& cp);

/// 从磁盘加载并校验 `<key>.partial.meta` 断点文件。
/// Loads and validates a `<key>.partial.meta` checkpoint file from disk.
std::optional<PartialCheckpoint> LoadPartialCheckpoint(
    const std::string& meta_path);

/// 确保磁盘缓存索引已加载到内存（幂等、线程安全）。
/// Lazily loads the on-disk cache index into memory (idempotent, thread-safe).
void EnsureIndexLoaded();

/// 立即将脏索引刷盘持久化（通常在插件销毁或切换目录时调用）。
/// Immediately flushes any pending dirty cache index updates to disk.
void FlushIndexNow(const std::string& override_subdir = "");

/// 将 URL 或自定义键解析为规范缓存键（优先匹配已有键，否则计算 SHA-256）。
/// Resolves a URL or custom key to its canonical cache key.
std::string ResolveKey(const std::string& key_or_url,
                       const std::string& custom_key = "");

/// 查找已有缓存条目，并在未过期且非强制刷新时更新命中计数并返回命中结果。
/// Looks up an existing cache entry; returns a fresh cache-hit outcome when
/// valid and not force-refreshed.
struct LookupForDownloadResult {
  bool has_existing = false;
  LinuxCacheRecord existing;
  std::optional<DownloadOutcome> fresh_hit;
};
LookupForDownloadResult LookupForDownload(const std::string& key,
                                          const DownloadRequest& request,
                                          int64_t now_ms,
                                          bool record_miss);

/// 收到 HTTP 304 后刷新已有缓存条目的过期时间、校验器与命中统计。
/// Refreshes TTL, validators, and hit counters for an existing entry on 304.
LinuxCacheRecord RefreshEntryOn304(const std::string& key,
                                   const LinuxCacheRecord& fallback_existing,
                                   const DownloadRequest& request,
                                   const HttpHeaderMeta& meta,
                                   const ConfigSnapshot& cfg);

/// 将新写入磁盘的缓存条目插入或更新至索引，并按需触发配额淘汰。
/// Upserts a newly cached record into the index and enforces quota if enabled.
void UpsertEntry(const LinuxCacheRecord& rec, const ConfigSnapshot& cfg);

/// 查询单个缓存条目（可选忽略过期条目）。
/// Retrieves a single cache entry, optionally ignoring expired entries.
std::optional<LinuxCacheRecord> GetEntry(const std::string& key_or_url,
                                         bool ignore_expired);

/// 读取单个缓存条目对应的完整字节内容。
/// Reads raw file bytes for a cached entry, or `std::nullopt` if missing/expired.
std::optional<std::vector<uint8_t>> ReadEntryBytes(
    const std::string& key_or_url,
    bool ignore_expired);

/// 检查指定键或 URL 是否存在于有效缓存中。
/// Checks whether `key_or_url` exists in the cache.
bool ContainsEntry(const std::string& key_or_url, bool ignore_expired);

/// 将内存字节写入磁盘缓存并登记到索引。
/// Stores raw bytes directly into the disk cache and updates the index.
struct PutOperationResult {
  bool ok = false;
  std::string error_code;
  std::string error_message;
  LinuxCacheRecord entry;
};
PutOperationResult PutBytesToCache(const std::string& clean_key,
                                   const std::vector<uint8_t>& bytes,
                                   const std::string& url,
                                   const std::string& file_extension,
                                   const std::string& mime_type,
                                   const std::string& tag,
                                   const std::optional<int64_t>& ttl_opt,
                                   bool pinned);

/// 流式复制本地文件到磁盘缓存并计算 SHA-256 摘要。
/// Streams a local source file into the disk cache while computing SHA-256.
PutOperationResult PutFileToCache(const std::string& clean_key,
                                  const std::string& clean_source,
                                  const std::string& url,
                                  const std::string& file_extension,
                                  const std::string& mime_type,
                                  const std::string& tag,
                                  const std::optional<int64_t>& ttl_opt,
                                  bool pinned);

/// 更新缓存条目的固定（pinned）保护状态。
/// Sets or clears the pinned flag on a cached entry.
bool SetEntryPinned(const std::string& key_or_url, bool pinned);

/// 移除单个缓存条目及其磁盘文件。
/// Removes a single cache entry and its backing disk file.
bool RemoveEntry(const std::string& key_or_url);

/// 移除指定标签下的全部缓存条目，返回移除数量。
/// Removes all cache entries matching `tag`, returning the removed count.
int64_t RemoveEntriesByTag(const std::string& tag);

/// 清理所有已过期且未固定的缓存条目，返回移除数量。
/// Removes all expired non-pinned cache entries, returning the removed count.
int64_t RemoveExpiredEntries();

/// 按当前淘汰策略将缓存总体积裁剪至 `max_bytes` 以内，返回淘汰数量。
/// Trims the cache down to `max_bytes` using the configured eviction policy.
int64_t TrimCacheToSize(int64_t max_bytes);

/// 清空缓存目录条目（可选包含固定条目），返回清除数量。
/// Clears cached entries (optionally including pinned ones).
int64_t ClearAllEntries(bool include_pinned);

/// 列出符合标签与过期过滤条件的缓存条目，按最近访问时间倒序排列。
/// Lists cache entries filtered by tag/expiration, sorted by recency.
std::vector<LinuxCacheRecord> ListCacheEntries(
    const std::optional<std::string>& tag_opt,
    bool include_expired);

/// 汇总当前缓存统计信息（条目数、总字节数、命中/未命中/淘汰数与按标签分布）。
/// Aggregates current cache statistics and per-tag byte totals.
struct CacheStatsSnapshot {
  int64_t total_entries = 0;
  int64_t total_bytes = 0;
  int64_t expired_count = 0;
  int64_t pinned_count = 0;
  int64_t max_bytes = 0;
  std::string cache_dir;
  int64_t hits = 0;
  int64_t misses = 0;
  int64_t evictions = 0;
  std::map<std::string, int64_t> bytes_by_tag;
};
CacheStatsSnapshot CollectCacheStats();

/// 清理过期断点文件以及无对应 `.partial.meta` 的非活跃孤立 `.partial` / `.partial.meta.tmp` 文件。
/// Cleans up expired checkpoints as well as orphaned non-active `.partial` and
/// `.partial.meta.tmp` files that lack a valid `.partial.meta`.
int64_t CleanupExpiredPartialFiles(const std::string& root_dir,
                                   const std::set<std::string>& active_keys);

/// 列出所有未过期且有效的断点记录（同时顺带清理过期与孤立文件），按 `updated_at_ms` 倒序排列。
/// Lists all valid non-expired checkpoints (cleaning expired/orphaned files)
/// sorted by `updated_at_ms` descending.
std::vector<PartialCheckpoint> ListIncompleteDownloads(
    const std::string& root_dir,
    const std::set<std::string>& active_keys);

/// 清理所有非进行中的未完成断点文件（包含孤立 `.partial` 与 `.partial.meta.tmp`），返回清理键数量。
/// Removes all non-in-flight incomplete checkpoint files (including orphaned
/// `.partial` and `.partial.meta.tmp`), returning the number of cleaned keys.
int64_t ClearIncompleteDownloads(const std::string& root_dir,
                                 const std::set<std::string>& active_keys);

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_STORAGE_INDEX_H_
