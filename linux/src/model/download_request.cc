#include "download_request.h"

#include <algorithm>
#include <climits>

#include "../util/cache_utils.h"

namespace xue_hua_cache {

DownloadRequest ParseDownloadRequest(XueHuaCacheWireCacheRequest* wire) {
  DownloadRequest request;
  if (!wire) return request;
  const gchar* raw_url = xue_hua_cache_wire_cache_request_get_url(wire);
  request.url = TrimAscii(raw_url ? raw_url : "");
  const gchar* raw_custom =
      xue_hua_cache_wire_cache_request_get_custom_key(wire);
  if (raw_custom) request.custom_key = raw_custom;
  const gchar* raw_tag = xue_hua_cache_wire_cache_request_get_tag(wire);
  if (raw_tag) request.tag = raw_tag;
  const gchar* raw_ext =
      xue_hua_cache_wire_cache_request_get_file_extension(wire);
  if (raw_ext) request.file_ext = raw_ext;
  request.headers =
      ExtractFlStringMap(xue_hua_cache_wire_cache_request_get_headers(wire));
  int64_t* ttl_ptr = xue_hua_cache_wire_cache_request_get_ttl_seconds(wire);
  if (ttl_ptr != nullptr) {
    request.has_ttl = true;
    request.ttl_sec = *ttl_ptr;
  }
  request.force_refresh =
      xue_hua_cache_wire_cache_request_get_force_refresh(wire) != FALSE;
  request.fallback_on_error =
      xue_hua_cache_wire_cache_request_get_fallback_to_cache_on_error(wire) !=
      FALSE;
  request.pinned = xue_hua_cache_wire_cache_request_get_pinned(wire) != FALSE;
  request.checksum_alg =
      xue_hua_cache_wire_cache_request_get_checksum_algorithm(wire);
  const gchar* raw_checksum =
      xue_hua_cache_wire_cache_request_get_expected_checksum(wire);
  if (raw_checksum) {
    request.expected_checksum = AsciiLower(TrimAscii(raw_checksum));
  }
  if (gboolean* chunked_ptr =
          xue_hua_cache_wire_cache_request_get_enable_chunked_download(wire)) {
    request.enable_chunked_download = (*chunked_ptr != FALSE);
  }
  if (int64_t* threads_ptr =
          xue_hua_cache_wire_cache_request_get_chunk_download_threads(wire)) {
    const int64_t clamped = std::min<int64_t>(
        std::max<int64_t>(1, *threads_ptr), static_cast<int64_t>(INT_MAX));
    request.chunk_download_threads = static_cast<int>(clamped);
  }
  if (int64_t* chunk_size_ptr =
          xue_hua_cache_wire_cache_request_get_chunk_size_bytes(wire)) {
    request.chunk_size_bytes = std::max(kMinChunkBytes, *chunk_size_ptr);
  }
  if (gboolean* resumable_ptr =
          xue_hua_cache_wire_cache_request_get_enable_resumable_download(
              wire)) {
    request.enable_resumable_download = (*resumable_ptr != FALSE);
  }
  return request;
}

}  // namespace xue_hua_cache
