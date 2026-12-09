#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_STORAGE_INDEX_SNAPSHOT_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_STORAGE_INDEX_SNAPSHOT_H_

#include <cstdint>
#include <vector>

#include "../model/cache_record.h"

namespace xue_hua_navite_cache_manager {

/// 磁盘索引持久化刷盘快照 / Snapshot captured for atomic disk index persistence.
struct IndexSnapshot {
  int64_t hit = 0;
  int64_t miss = 0;
  int64_t eviction = 0;
  std::vector<CacheRecord> entries;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_STORAGE_INDEX_SNAPSHOT_H_
