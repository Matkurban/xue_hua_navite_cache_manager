#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "cache_record.h"
#include "../util/cache_utils.h"

namespace xue_hua_navite_cache_manager {

WireCacheEntry CacheRecord::ToWireEntry() const {
  return WireCacheEntry(
      key, url, file_path, size_bytes, created_at_ms, last_accessed_at_ms,
      expires_at_ms, hit_count, tag.empty() ? nullptr : &tag,
      mime_type.empty() ? nullptr : &mime_type, etag.empty() ? nullptr : &etag,
      last_modified.empty() ? nullptr : &last_modified,
      checksum.empty() ? nullptr : &checksum,
      WireChecksumFromString(checksum_algorithm), pinned);
}

}  // namespace xue_hua_navite_cache_manager
