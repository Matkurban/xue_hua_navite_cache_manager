#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_LINUX_CACHE_RECORD_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_LINUX_CACHE_RECORD_H_

#include <cstdint>
#include <string>

#include "../../messages.g.h"

namespace xue_hua_cache {

/// 内存中维护的 Linux 磁盘缓存条目记录。
/// In-memory metadata record for a cached file on Linux.
struct LinuxCacheRecord {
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

  /// 判断当前缓存条目在指定时间戳是否已过期。
  /// Returns true if this cache record is expired at `now_ms`.
  bool IsExpired(int64_t now_ms) const {
    return expires_at_ms > 0 && now_ms > expires_at_ms;
  }

  /// 转换为 Pigeon Wire 层的 `XueHuaCacheWireCacheEntry` 对象。
  /// Converts this record to a newly allocated Pigeon wire cache entry.
  XueHuaCacheWireCacheEntry* ToWireEntry() const;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_LINUX_CACHE_RECORD_H_
