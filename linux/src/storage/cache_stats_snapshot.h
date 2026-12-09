#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_CACHE_STATS_SNAPSHOT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_CACHE_STATS_SNAPSHOT_H_

#include <cstdint>
#include <map>
#include <string>

namespace xue_hua_cache {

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

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_CACHE_STATS_SNAPSHOT_H_
