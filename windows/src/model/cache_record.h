#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CACHE_RECORD_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CACHE_RECORD_H_

#include <cstdint>
#include <string>

#include "../../messages.g.h"

namespace xue_hua_navite_cache_manager {

/// 磁盘缓存条目元数据记录。
///
/// Metadata record for a committed cached file entry on Windows.
struct CacheRecord {
  std::string key;
  std::string url;
  std::string file_path;
  int64_t size_bytes = 0;
  int64_t created_at_ms = 0;
  int64_t last_accessed_at_ms = 0;
  int64_t expires_at_ms = 0;
  int64_t hit_count = 0;
  std::string tag;
  std::string mime_type;
  std::string etag;
  std::string last_modified;
  std::string checksum;
  std::string checksum_algorithm = "none";
  bool pinned = false;

  /// 判断条目在 [now_ms] 时刻是否已过期 / Returns whether the entry is expired at [now_ms].
  bool IsExpired(int64_t now_ms) const {
    return expires_at_ms > 0 && now_ms > expires_at_ms;
  }

  /// 转换为 Pigeon 传输层条目 / Converts to Pigeon wire entry.
  WireCacheEntry ToWireEntry() const;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CACHE_RECORD_H_
