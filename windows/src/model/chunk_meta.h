#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CHUNK_META_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CHUNK_META_H_

#include <cstdint>

namespace xue_hua_navite_cache_manager {

/// 单个分片的断点状态记录（所有并发读写均由外层协调互斥锁保护）。
///
/// Checkpoint record for a single download chunk (synchronized via coordinator mutex).
struct ChunkMeta {
  int index = 0;
  int64_t start = 0;
  int64_t end = 0;
  int64_t downloaded = 0;

  int64_t Length() const { return end >= start ? (end - start + 1) : 0; }
  bool IsComplete() const { return downloaded >= Length(); }
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CHUNK_META_H_
