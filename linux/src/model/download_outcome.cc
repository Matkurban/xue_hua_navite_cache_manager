#include "download_outcome.h"

#include <glib.h>

namespace xue_hua_cache {

DownloadOutcome MakeFailure(const std::string& code,
                            const std::string& message) {
  DownloadOutcome out;
  out.ok = false;
  out.error_code = code;
  out.error_message = message;
  return out;
}

DownloadOutcome MakeSuccess(const LinuxCacheRecord& entry,
                            XueHuaCacheWireCacheResultSource source,
                            bool has_http_status,
                            int64_t http_status,
                            int64_t elapsed_ms,
                            bool used_chunked,
                            bool resumed_from_partial,
                            int64_t chunk_count,
                            int64_t threads_used) {
  DownloadOutcome out;
  out.ok = true;
  out.entry = entry;
  out.source = source;
  out.has_http_status = has_http_status;
  out.http_status = http_status;
  out.elapsed_ms = elapsed_ms;
  out.used_chunked_download = used_chunked;
  out.resumed_from_partial = resumed_from_partial;
  out.chunk_count = chunk_count;
  out.threads_used = threads_used;
  return out;
}

XueHuaCacheWireCacheFetchResult* OutcomeToWireResult(
    const DownloadOutcome& outcome) {
  g_autoptr(XueHuaCacheWireCacheEntry) wire_entry = outcome.entry.ToWireEntry();
  int64_t status_val = outcome.http_status;
  return xue_hua_cache_wire_cache_fetch_result_new(
      wire_entry, outcome.source,
      outcome.has_http_status ? &status_val : nullptr, outcome.elapsed_ms,
      outcome.used_chunked_download ? TRUE : FALSE,
      outcome.resumed_from_partial ? TRUE : FALSE, outcome.chunk_count,
      outcome.threads_used);
}

}  // namespace xue_hua_cache
