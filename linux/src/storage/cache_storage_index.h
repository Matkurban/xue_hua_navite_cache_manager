#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_CACHE_STORAGE_INDEX_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_CACHE_STORAGE_INDEX_H_

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "../config/config_snapshot.h"
#include "../model/download_request.h"
#include "../model/http_header_meta.h"
#include "../model/linux_cache_record.h"
#include "../model/partial_checkpoint.h"
#include "cache_stats_snapshot.h"
#include "lookup_for_download_result.h"
#include "put_operation_result.h"

namespace xue_hua_cache {

ConfigSnapshot ReadConfigSnapshot();

void ApplyConfigUpdate(int64_t max_bytes,
                       int max_entries,
                       int64_t default_ttl,
                       const std::string& policy,
                       const std::string& trimmed_subdir,
                       int max_concurrent_downloads,
                       int connect_timeout_ms,
                       int read_timeout_ms,
                       const std::map<std::string, std::string>& default_headers,
                       bool respect_http,
                       bool auto_trim,
                       bool enable_chunked,
                       int chunk_threads,
                       int64_t min_chunked_bytes,
                       int64_t chunk_size_bytes,
                       bool enable_resumable,
                       int max_chunk_retries,
                       int chunk_retry_delay_ms,
                       int64_t incomplete_ttl_sec,
                       int max_total_connections);

std::string ResolveCacheRootPath(const std::string& subdirectory);

std::string GetCacheRootDir(bool create_if_missing = true);

std::string PartialFilePath(const std::string& root_dir,
                            const std::string& key);

std::string PartialMetaPath(const std::string& root_dir,
                            const std::string& key);

void DeletePartialFiles(const std::string& root_dir, const std::string& key);

bool SavePartialCheckpoint(const std::string& root_dir,
                           const PartialCheckpoint& cp);

std::optional<PartialCheckpoint> LoadPartialCheckpoint(
    const std::string& meta_path);

void EnsureIndexLoaded();

void FlushIndexNow(const std::string& override_subdir = "");

std::string ResolveKey(const std::string& key_or_url,
                       const std::string& custom_key = "");

LookupForDownloadResult LookupForDownload(const std::string& key,
                                          const DownloadRequest& request,
                                          int64_t now_ms,
                                          bool record_miss);

std::optional<LinuxCacheRecord> RefreshEntryOn304(
    const std::string& key,
    const LinuxCacheRecord& fallback_existing,
    const DownloadRequest& request,
    const HttpHeaderMeta& meta,
    const ConfigSnapshot& cfg);

void UpsertEntry(const LinuxCacheRecord& rec, const ConfigSnapshot& cfg);

std::optional<LinuxCacheRecord> GetEntry(const std::string& key_or_url,
                                         bool ignore_expired);

std::optional<std::vector<uint8_t>> ReadEntryBytes(
    const std::string& key_or_url,
    bool ignore_expired);

bool ContainsEntry(const std::string& key_or_url, bool ignore_expired);

PutOperationResult PutBytesToCache(const std::string& clean_key,
                                   const std::vector<uint8_t>& bytes,
                                   const std::string& url,
                                   const std::string& file_extension,
                                   const std::string& mime_type,
                                   const std::string& tag,
                                   const std::optional<int64_t>& ttl_opt,
                                   bool pinned);

PutOperationResult PutFileToCache(const std::string& clean_key,
                                  const std::string& clean_source,
                                  const std::string& url,
                                  const std::string& file_extension,
                                  const std::string& mime_type,
                                  const std::string& tag,
                                  const std::optional<int64_t>& ttl_opt,
                                  bool pinned);

bool SetEntryPinned(const std::string& key_or_url, bool pinned);

bool RemoveEntry(const std::string& key_or_url);

int64_t RemoveEntriesByTag(const std::string& tag);

int64_t RemoveExpiredEntries();

int64_t TrimCacheToSize(int64_t max_bytes);

int64_t ClearAllEntries(bool include_pinned);

std::vector<LinuxCacheRecord> ListCacheEntries(
    const std::optional<std::string>& tag_opt,
    bool include_expired);

CacheStatsSnapshot CollectCacheStats();

int64_t CleanupExpiredPartialFiles(const std::string& root_dir,
                                   const std::set<std::string>& active_keys);

std::vector<PartialCheckpoint> ListIncompleteDownloads(
    const std::string& root_dir,
    const std::set<std::string>& active_keys);

int64_t ClearIncompleteDownloads(const std::string& root_dir,
                                 const std::set<std::string>& active_keys);

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_CACHE_STORAGE_INDEX_H_
