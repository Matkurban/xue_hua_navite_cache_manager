#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "partial_download_meta.h"

#include <algorithm>

namespace xue_hua_navite_cache_manager {

int64_t PartialDownloadMeta::DownloadedBytes() const {
  int64_t sum = 0;
  for (const auto& c : chunks) {
    sum += std::min<int64_t>(c.downloaded, c.Length());
  }
  return sum;
}

int PartialDownloadMeta::CompletedChunks() const {
  int count = 0;
  for (const auto& c : chunks) {
    if (c.IsComplete()) count++;
  }
  return count;
}

WireCacheIncompleteDownload PartialDownloadMeta::ToWire() const {
  return WireCacheIncompleteDownload(
      key, url, total_bytes, DownloadedBytes(),
      static_cast<int64_t>(chunks.size()),
      static_cast<int64_t>(CompletedChunks()), etag.empty() ? nullptr : &etag,
      last_modified.empty() ? nullptr : &last_modified, updated_at_ms,
      expires_at_ms);
}

}  // namespace xue_hua_navite_cache_manager
