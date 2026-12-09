#include "linux_cache_record.h"

#include "../util/cache_utils.h"

namespace xue_hua_cache {

XueHuaCacheWireCacheEntry* LinuxCacheRecord::ToWireEntry() const {
  return xue_hua_cache_wire_cache_entry_new(
      key.c_str(), url.c_str(), file_path.c_str(), size_bytes, created_at_ms,
      last_accessed_at_ms, expires_at_ms, hit_count,
      tag.empty() ? nullptr : tag.c_str(),
      mime_type.empty() ? nullptr : mime_type.c_str(),
      etag.empty() ? nullptr : etag.c_str(),
      last_modified.empty() ? nullptr : last_modified.c_str(),
      checksum.empty() ? nullptr : checksum.c_str(),
      WireChecksumFromString(checksum_algorithm), pinned ? TRUE : FALSE);
}

}  // namespace xue_hua_cache
