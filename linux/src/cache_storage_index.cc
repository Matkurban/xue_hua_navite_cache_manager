#include "cache_storage_index.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <glib.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <fstream>
#include <mutex>
#include <sstream>
#include <thread>

#include "cache_utils.h"

namespace xue_hua_cache {

namespace {

std::mutex g_config_mutex;
int64_t g_max_disk_cache_bytes = 500LL * 1024LL * 1024LL;
int g_max_entries = 20000;
int64_t g_default_ttl_seconds = 7LL * 24LL * 3600LL;
std::string g_eviction_policy = "lru";
std::string g_cache_subdirectory = "xue_hua_network_cache";
int g_connect_timeout_ms = 15000;
int g_read_timeout_ms = 30000;
std::map<std::string, std::string> g_default_headers;
bool g_respect_http_cache_headers = true;
bool g_auto_trim_on_write = true;
bool g_enable_chunked_download = true;
int g_chunk_download_threads = 3;
int64_t g_min_chunked_download_bytes = 1LL * 1024LL * 1024LL;
int64_t g_chunk_size_bytes = 2LL * 1024LL * 1024LL;
bool g_enable_resumable_download = true;
int g_max_chunk_retries = 3;
int g_chunk_retry_delay_ms = 500;
int64_t g_incomplete_download_ttl_seconds = 24LL * 3600LL;
int g_max_total_download_connections = 12;

std::mutex g_index_mutex;
std::mutex g_meta_io_mutex;
std::map<std::string, LinuxCacheRecord> g_entries;
int64_t g_total_cached_bytes = 0;
int64_t g_hit_count = 0;
int64_t g_miss_count = 0;
int64_t g_eviction_count = 0;
bool g_index_loaded = false;
std::atomic<bool> g_index_dirty{false};

std::string GetIndexFilePath(const std::string& subdirectory = "") {
  const std::string root = subdirectory.empty()
                               ? GetCacheRootDir(false)
                               : ResolveCacheRootPath(subdirectory);
  return root + "/cache_index_v1.tsv";
}

/// 后台防抖索引持久化协调器，合并高频写入并在退出前自动刷盘。
/// Debounced background index persistence coordinator coalescing frequent
/// metadata updates and flushing cleanly on shutdown.
class PersistCoordinator {
 public:
  PersistCoordinator() {
    thread_ = std::thread([this]() { Loop(); });
  }
  PersistCoordinator(const PersistCoordinator&) = delete;
  PersistCoordinator& operator=(const PersistCoordinator&) = delete;

  ~PersistCoordinator() {
    {
      std::lock_guard<std::mutex> lock(mu_);
      stopping_ = true;
      scheduled_ = true;
      deadline_ = std::chrono::steady_clock::now();
    }
    cv_.notify_all();
    if (thread_.joinable()) {
      thread_.join();
    }
  }

  void Schedule() {
    g_index_dirty.store(true, std::memory_order_release);
    {
      std::lock_guard<std::mutex> lock(mu_);
      deadline_ =
          std::chrono::steady_clock::now() + std::chrono::milliseconds(600);
      scheduled_ = true;
    }
    cv_.notify_one();
  }

  void FlushNow(const std::string& override_subdir = "") {
    std::lock_guard<std::mutex> flush_lock(flush_mutex_);
    if (!g_index_dirty.load(std::memory_order_acquire)) {
      return;
    }
    std::string target_subdir = override_subdir;
    if (target_subdir.empty()) {
      std::lock_guard<std::mutex> lock(g_config_mutex);
      target_subdir = g_cache_subdirectory;
    }
    const std::string root_dir = ResolveCacheRootPath(target_subdir);
    const std::string index_path = root_dir + "/cache_index_v1.tsv";

    int64_t snap_hit = 0;
    int64_t snap_miss = 0;
    int64_t snap_eviction = 0;
    std::vector<LinuxCacheRecord> snap_entries;
    {
      std::lock_guard<std::mutex> lock(g_index_mutex);
      if (!g_index_dirty.exchange(false, std::memory_order_acq_rel)) {
        return;
      }
      snap_hit = g_hit_count;
      snap_miss = g_miss_count;
      snap_eviction = g_eviction_count;
      snap_entries.reserve(g_entries.size());
      for (const auto& kv : g_entries) {
        snap_entries.push_back(kv.second);
      }
    }

    g_mkdir_with_parents(root_dir.c_str(), 0755);
    const std::string tmp_path = index_path + "." + UniqueTempSuffix() + ".tmp";
    bool wrote = false;
    {
      std::ofstream out(tmp_path, std::ios::trunc);
      if (out.is_open()) {
        out << snap_hit << " " << snap_miss << " " << snap_eviction << "\n";
        for (const auto& r : snap_entries) {
          out << SanitizeTsvField(r.key) << "\t"
              << SanitizeTsvField(r.url) << "\t"
              << SanitizeTsvField(r.file_path) << "\t" << r.size_bytes << "\t"
              << r.created_at_ms << "\t" << r.last_accessed_at_ms << "\t"
              << r.expires_at_ms << "\t" << r.hit_count << "\t"
              << SanitizeTsvField(r.tag) << "\t"
              << SanitizeTsvField(r.mime_type) << "\t"
              << SanitizeTsvField(r.etag) << "\t"
              << SanitizeTsvField(r.last_modified) << "\t"
              << SanitizeTsvField(r.checksum) << "\t"
              << SanitizeTsvField(r.checksum_algorithm) << "\t"
              << (r.pinned ? "1" : "0") << "\n";
        }
        out.flush();
        out.close();
        wrote = static_cast<bool>(out);
      }
    }
    if (!wrote || std::rename(tmp_path.c_str(), index_path.c_str()) != 0) {
      std::remove(tmp_path.c_str());
      g_index_dirty.store(true, std::memory_order_release);
    }
  }

 private:
  void Loop() {
    std::unique_lock<std::mutex> lock(mu_);
    while (!stopping_) {
      if (!scheduled_) {
        cv_.wait(lock, [this]() { return stopping_ || scheduled_; });
        continue;
      }
      const auto target = deadline_;
      cv_.wait_until(lock, target, [this, target]() {
        return stopping_ || deadline_ != target;
      });
      if (stopping_) break;
      if (std::chrono::steady_clock::now() < deadline_) continue;
      scheduled_ = false;
      lock.unlock();
      FlushNow();
      lock.lock();
    }
    lock.unlock();
    FlushNow();
  }

  std::mutex mu_;
  std::mutex flush_mutex_;
  std::condition_variable cv_;
  std::thread thread_;
  bool stopping_ = false;
  bool scheduled_ = false;
  std::chrono::steady_clock::time_point deadline_{};
};

PersistCoordinator& GetPersistCoordinator() {
  static PersistCoordinator coordinator;
  return coordinator;
}

void PersistIndexLocked() { GetPersistCoordinator().Schedule(); }

int RemoveExpiredLocked(const std::string& protected_key = "") {
  const int64_t now = CurrentTimeMs();
  std::vector<std::string> expired;
  for (const auto& kv : g_entries) {
    if (!kv.second.pinned && kv.first != protected_key &&
        kv.second.IsExpired(now)) {
      expired.push_back(kv.first);
    }
  }
  for (const auto& k : expired) {
    auto it = g_entries.find(k);
    if (it != g_entries.end()) {
      std::remove(it->second.file_path.c_str());
      g_total_cached_bytes =
          std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
      g_entries.erase(it);
    }
  }
  g_eviction_count += static_cast<int64_t>(expired.size());
  return static_cast<int>(expired.size());
}

int EnforceQuotaLocked(int64_t target_max_bytes,
                       int max_entries,
                       const std::string& eviction_policy,
                       const std::string& protected_key) {
  int evicted = RemoveExpiredLocked(protected_key);
  if (eviction_policy == "ttlOnly") return evicted;

  if (g_total_cached_bytes <= target_max_bytes &&
      static_cast<int>(g_entries.size()) <= max_entries) {
    return evicted;
  }

  std::vector<LinuxCacheRecord> candidates;
  candidates.reserve(g_entries.size());
  for (const auto& kv : g_entries) {
    if (!kv.second.pinned && kv.first != protected_key) {
      candidates.push_back(kv.second);
    }
  }
  std::sort(candidates.begin(), candidates.end(),
            [&eviction_policy](const LinuxCacheRecord& a,
                               const LinuxCacheRecord& b) {
              if (eviction_policy == "lfu") {
                if (a.hit_count != b.hit_count) return a.hit_count < b.hit_count;
                return a.last_accessed_at_ms < b.last_accessed_at_ms;
              }
              if (eviction_policy == "fifo") {
                return a.created_at_ms < b.created_at_ms;
              }
              return a.last_accessed_at_ms < b.last_accessed_at_ms;
            });

  for (const auto& cand : candidates) {
    if (g_total_cached_bytes <= target_max_bytes &&
        static_cast<int>(g_entries.size()) <= max_entries) {
      break;
    }
    auto it = g_entries.find(cand.key);
    if (it != g_entries.end()) {
      std::remove(it->second.file_path.c_str());
      g_total_cached_bytes =
          std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
      g_entries.erase(it);
      evicted++;
      g_eviction_count++;
    }
  }
  return evicted;
}

std::optional<PartialCheckpoint> LoadPartialCheckpointUnlocked(
    const std::string& meta_path) {
  std::ifstream in(meta_path);
  if (!in.is_open()) return std::nullopt;
  std::string header;
  if (!std::getline(in, header)) return std::nullopt;
  std::vector<std::string> cols;
  {
    std::stringstream ss(header);
    std::string item;
    while (std::getline(ss, item, '\t')) cols.push_back(item);
    if (!header.empty() && header.back() == '\t') cols.emplace_back();
  }
  if (cols.size() < 10 || cols[0] != "v1") return std::nullopt;

  PartialCheckpoint cp;
  try {
    cp.key = cols[1];
    cp.url = cols[2];
    cp.total_bytes = std::stoll(cols[3]);
    cp.etag = cols[4];
    cp.last_modified = cols[5];
    cp.content_type = cols[6];
    cp.cache_control = cols[7];
    cp.updated_at_ms = std::stoll(cols[8]);
    cp.expires_at_ms = std::stoll(cols[9]);
  } catch (...) {
    return std::nullopt;
  }
  if (cp.key.empty() || cp.url.empty() || cp.total_bytes <= 0) {
    return std::nullopt;
  }

  std::string line;
  while (std::getline(in, line)) {
    if (line.empty()) continue;
    std::vector<std::string> parts;
    std::stringstream ss(line);
    std::string item;
    while (std::getline(ss, item, '\t')) parts.push_back(item);
    if (parts.size() < 5) return std::nullopt;
    try {
      ChunkSpec spec;
      spec.index = std::stoi(parts[0]);
      spec.start = std::stoll(parts[1]);
      spec.end = std::stoll(parts[2]);
      spec.written = std::stoll(parts[3]);
      spec.done = (parts[4] == "1");
      if (spec.start < 0 || spec.end < spec.start ||
          spec.end >= cp.total_bytes || spec.written < 0 ||
          spec.written > spec.ExpectedLength()) {
        return std::nullopt;
      }
      cp.chunks.push_back(spec);
    } catch (...) {
      return std::nullopt;
    }
  }
  if (cp.chunks.empty()) return std::nullopt;
  std::sort(cp.chunks.begin(), cp.chunks.end(),
            [](const ChunkSpec& a, const ChunkSpec& b) {
              return a.start < b.start;
            });
  int64_t expected_start = 0;
  for (const auto& c : cp.chunks) {
    if (c.start != expected_start) return std::nullopt;
    expected_start = c.end + 1;
  }
  if (expected_start != cp.total_bytes) return std::nullopt;
  return cp;
}

}  // namespace

ConfigSnapshot ReadConfigSnapshot() {
  ConfigSnapshot s;
  std::lock_guard<std::mutex> lock(g_config_mutex);
  s.max_bytes = g_max_disk_cache_bytes;
  s.max_entries = g_max_entries;
  s.default_ttl = g_default_ttl_seconds;
  s.policy = g_eviction_policy;
  s.connect_timeout_ms = g_connect_timeout_ms;
  s.read_timeout_ms = g_read_timeout_ms;
  s.default_headers = g_default_headers;
  s.respect_http = g_respect_http_cache_headers;
  s.auto_trim = g_auto_trim_on_write;
  s.enable_chunked = g_enable_chunked_download;
  s.chunk_threads = g_chunk_download_threads;
  s.min_chunked_bytes = g_min_chunked_download_bytes;
  s.chunk_size_bytes = g_chunk_size_bytes;
  s.enable_resumable = g_enable_resumable_download;
  s.max_chunk_retries = g_max_chunk_retries;
  s.chunk_retry_delay_ms = g_chunk_retry_delay_ms;
  s.incomplete_ttl_sec = g_incomplete_download_ttl_seconds;
  s.max_total_connections = g_max_total_download_connections;
  return s;
}

void ApplyConfigUpdate(
    int64_t max_bytes,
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
    int max_total_connections) {
  std::string prev_subdir;
  std::string next_subdir;
  {
    std::lock_guard<std::mutex> lock(g_config_mutex);
    prev_subdir = g_cache_subdirectory;
    g_max_disk_cache_bytes = max_bytes;
    g_max_entries = max_entries;
    g_default_ttl_seconds = default_ttl;
    g_eviction_policy = policy;
    next_subdir = trimmed_subdir.empty()
                      ? prev_subdir
                      : SanitizeCacheSubdirectory(trimmed_subdir);
    g_connect_timeout_ms = connect_timeout_ms;
    g_read_timeout_ms = read_timeout_ms;
    g_default_headers = default_headers;
    g_respect_http_cache_headers = respect_http;
    g_auto_trim_on_write = auto_trim;
    g_enable_chunked_download = enable_chunked;
    g_chunk_download_threads = chunk_threads;
    g_min_chunked_download_bytes = min_chunked_bytes;
    g_chunk_size_bytes = chunk_size_bytes;
    g_enable_resumable_download = enable_resumable;
    g_max_chunk_retries = max_chunk_retries;
    g_chunk_retry_delay_ms = chunk_retry_delay_ms;
    g_incomplete_download_ttl_seconds = incomplete_ttl_sec;
    g_max_total_download_connections = max_total_connections;
  }

  GetDownloadPool().SetLimit(max_concurrent_downloads);
  GetConnectionSemaphore().SetLimit(max_total_connections);

  if (prev_subdir != next_subdir) {
    GetPersistCoordinator().FlushNow(prev_subdir);
    {
      std::lock_guard<std::mutex> cfg_lock(g_config_mutex);
      std::lock_guard<std::mutex> idx_lock(g_index_mutex);
      g_cache_subdirectory = next_subdir;
      g_index_dirty.store(false, std::memory_order_release);
      g_index_loaded = false;
      g_entries.clear();
      g_total_cached_bytes = 0;
      g_hit_count = 0;
      g_miss_count = 0;
      g_eviction_count = 0;
    }
  }

  EnsureIndexLoaded();
  if (auto_trim) {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    const int evicted =
        EnforceQuotaLocked(max_bytes, max_entries, policy, "");
    if (evicted > 0) PersistIndexLocked();
  }
}

std::string ResolveCacheRootPath(const std::string& subdirectory) {
  const std::string safe_subdir = SanitizeCacheSubdirectory(subdirectory);
  const gchar* base = g_get_user_cache_dir();
  return std::string(base ? base : "/tmp") + "/" + safe_subdir;
}

std::string GetCacheRootDir(bool create_if_missing) {
  std::string subdir;
  {
    std::lock_guard<std::mutex> lock(g_config_mutex);
    subdir = g_cache_subdirectory;
  }
  const std::string dir = ResolveCacheRootPath(subdir);
  if (create_if_missing) {
    g_mkdir_with_parents(dir.c_str(), 0755);
  }
  return dir;
}

std::string PartialFilePath(const std::string& root_dir,
                            const std::string& key) {
  return root_dir + "/" + SafeFileStem(key) + ".partial";
}

std::string PartialMetaPath(const std::string& root_dir,
                            const std::string& key) {
  return root_dir + "/" + SafeFileStem(key) + ".partial.meta";
}

void DeletePartialFiles(const std::string& root_dir, const std::string& key) {
  std::lock_guard<std::mutex> lock(g_meta_io_mutex);
  std::remove(PartialFilePath(root_dir, key).c_str());
  std::remove(PartialMetaPath(root_dir, key).c_str());
  std::remove((PartialMetaPath(root_dir, key) + ".tmp").c_str());
}

bool SavePartialCheckpoint(const std::string& root_dir,
                           const PartialCheckpoint& cp) {
  std::lock_guard<std::mutex> lock(g_meta_io_mutex);
  const std::string meta_path = PartialMetaPath(root_dir, cp.key);
  const std::string tmp_path = meta_path + "." + UniqueTempSuffix() + ".tmp";
  bool wrote = false;
  {
    std::ofstream out(tmp_path, std::ios::trunc);
    if (out.is_open()) {
      out << "v1\t" << SanitizeTsvField(cp.key) << "\t"
          << SanitizeTsvField(cp.url) << "\t" << cp.total_bytes << "\t"
          << SanitizeTsvField(cp.etag) << "\t"
          << SanitizeTsvField(cp.last_modified) << "\t"
          << SanitizeTsvField(cp.content_type) << "\t"
          << SanitizeTsvField(cp.cache_control) << "\t" << cp.updated_at_ms
          << "\t" << cp.expires_at_ms << "\n";
      for (const auto& c : cp.chunks) {
        out << c.index << "\t" << c.start << "\t" << c.end << "\t" << c.written
            << "\t" << (c.done ? "1" : "0") << "\n";
      }
      out.flush();
      out.close();
      wrote = static_cast<bool>(out);
    }
  }
  if (!wrote || std::rename(tmp_path.c_str(), meta_path.c_str()) != 0) {
    std::remove(tmp_path.c_str());
    return false;
  }
  return true;
}

std::optional<PartialCheckpoint> LoadPartialCheckpoint(
    const std::string& meta_path) {
  std::lock_guard<std::mutex> lock(g_meta_io_mutex);
  return LoadPartialCheckpointUnlocked(meta_path);
}

void EnsureIndexLoaded() {
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    if (g_index_loaded) return;
  }

  const std::string index_path = GetIndexFilePath();
  std::map<std::string, LinuxCacheRecord> loaded_entries;
  int64_t loaded_bytes = 0;
  int64_t loaded_hit = 0;
  int64_t loaded_miss = 0;
  int64_t loaded_eviction = 0;

  std::ifstream in(index_path);
  if (in.is_open()) {
    std::string line;
    if (std::getline(in, line)) {
      std::istringstream ss(line);
      ss >> loaded_hit >> loaded_miss >> loaded_eviction;
    }
    while (std::getline(in, line)) {
      if (line.empty()) continue;
      std::vector<std::string> parts;
      std::stringstream ss(line);
      std::string item;
      while (std::getline(ss, item, '\t')) {
        parts.push_back(item);
      }
      if (!line.empty() && line.back() == '\t') {
        parts.emplace_back();
      }
      if (parts.size() >= 15) {
        try {
          LinuxCacheRecord rec;
          rec.key = parts[0];
          rec.url = parts[1];
          rec.file_path = parts[2];
          rec.size_bytes = std::stoll(parts[3]);
          rec.created_at_ms = std::stoll(parts[4]);
          rec.last_accessed_at_ms = std::stoll(parts[5]);
          rec.expires_at_ms = std::stoll(parts[6]);
          rec.hit_count = std::stoll(parts[7]);
          rec.tag = parts[8];
          rec.mime_type = parts[9];
          rec.etag = parts[10];
          rec.last_modified = parts[11];
          rec.checksum = parts[12];
          rec.checksum_algorithm = parts[13];
          rec.pinned = (parts[14] == "1");
          if (!rec.key.empty() && !IsTransientFileName(rec.file_path) &&
              g_file_test(rec.file_path.c_str(), G_FILE_TEST_EXISTS)) {
            loaded_entries[rec.key] = rec;
            loaded_bytes += rec.size_bytes;
          }
        } catch (...) {
        }
      }
    }
  }

  std::lock_guard<std::mutex> lock(g_index_mutex);
  if (g_index_loaded) return;
  g_index_loaded = true;
  g_entries = std::move(loaded_entries);
  g_total_cached_bytes = loaded_bytes;
  g_hit_count = loaded_hit;
  g_miss_count = loaded_miss;
  g_eviction_count = loaded_eviction;
}

void FlushIndexNow(const std::string& override_subdir) {
  GetPersistCoordinator().FlushNow(override_subdir);
}

std::string ResolveKey(const std::string& key_or_url,
                       const std::string& custom_key) {
  const std::string trimmed = TrimAscii(custom_key);
  if (!trimmed.empty()) return trimmed;
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    if (g_entries.find(key_or_url) != g_entries.end()) {
      return key_or_url;
    }
  }
  return ComputeGLibHash(reinterpret_cast<const uint8_t*>(key_or_url.data()),
                         key_or_url.size(), "sha256");
}

LookupForDownloadResult LookupForDownload(const std::string& key,
                                          const DownloadRequest& request,
                                          int64_t now_ms,
                                          bool record_miss) {
  LookupForDownloadResult res;
  std::lock_guard<std::mutex> lock(g_index_mutex);
  auto it = g_entries.find(key);
  if (it != g_entries.end() &&
      g_file_test(it->second.file_path.c_str(), G_FILE_TEST_EXISTS)) {
    res.existing = it->second;
    res.has_existing = true;
    if (!request.force_refresh && !it->second.IsExpired(now_ms)) {
      it->second.last_accessed_at_ms = now_ms;
      it->second.hit_count++;
      if (!request.tag.empty()) it->second.tag = request.tag;
      if (request.pinned) it->second.pinned = true;
      g_hit_count++;
      PersistIndexLocked();
      res.fresh_hit = MakeSuccess(
          it->second,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_CACHE_HIT,
          false, 0, 0);
    }
  }
  if (!res.fresh_hit.has_value() && record_miss) {
    g_miss_count++;
  }
  return res;
}

std::optional<LinuxCacheRecord> RefreshEntryOn304(
    const std::string& key,
    const LinuxCacheRecord& fallback_existing,
    const DownloadRequest& request,
    const HttpHeaderMeta& meta,
    const ConfigSnapshot& cfg) {
  const int64_t now = CurrentTimeMs();
  const auto header_ttl = cfg.respect_http
                              ? ParseMaxAgeSeconds(meta.cache_control)
                              : std::nullopt;
  const int64_t ttl_sec =
      request.has_ttl ? request.ttl_sec
                      : (header_ttl ? *header_ttl : cfg.default_ttl);
  std::lock_guard<std::mutex> lock(g_index_mutex);
  auto it = g_entries.find(key);
  LinuxCacheRecord refreshed =
      (it != g_entries.end()) ? it->second : fallback_existing;
  if (!g_file_test(refreshed.file_path.c_str(), G_FILE_TEST_EXISTS)) {
    if (it != g_entries.end()) {
      g_total_cached_bytes =
          std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
      g_entries.erase(it);
      PersistIndexLocked();
    }
    return std::nullopt;
  }
  refreshed.last_accessed_at_ms = now;
  refreshed.expires_at_ms = now + ttl_sec * 1000LL;
  refreshed.hit_count += 1;
  if (!meta.etag.empty()) refreshed.etag = meta.etag;
  if (!meta.last_modified.empty()) {
    refreshed.last_modified = meta.last_modified;
  }
  if (!request.tag.empty()) refreshed.tag = request.tag;
  if (request.pinned) refreshed.pinned = true;
  if (it == g_entries.end()) {
    g_total_cached_bytes += refreshed.size_bytes;
  }
  g_hit_count++;
  g_entries[key] = refreshed;
  PersistIndexLocked();
  return refreshed;
}

void UpsertEntry(const LinuxCacheRecord& rec, const ConfigSnapshot& cfg) {
  std::lock_guard<std::mutex> lock(g_index_mutex);
  auto prev = g_entries.find(rec.key);
  if (prev != g_entries.end()) {
    g_total_cached_bytes =
        std::max<int64_t>(0, g_total_cached_bytes - prev->second.size_bytes);
    if (prev->second.file_path != rec.file_path) {
      std::remove(prev->second.file_path.c_str());
    }
  }
  g_entries[rec.key] = rec;
  g_total_cached_bytes += rec.size_bytes;
  if (cfg.auto_trim) {
    EnforceQuotaLocked(cfg.max_bytes, cfg.max_entries, cfg.policy, rec.key);
  }
  PersistIndexLocked();
}

std::optional<LinuxCacheRecord> GetEntry(const std::string& key_or_url,
                                         bool ignore_expired) {
  EnsureIndexLoaded();
  const std::string key = ResolveKey(key_or_url);
  std::lock_guard<std::mutex> lock(g_index_mutex);
  auto it = g_entries.find(key);
  const int64_t now = CurrentTimeMs();
  if (it == g_entries.end()) {
    g_miss_count++;
    return std::nullopt;
  }
  if (!g_file_test(it->second.file_path.c_str(), G_FILE_TEST_EXISTS)) {
    g_total_cached_bytes =
        std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
    g_entries.erase(it);
    g_miss_count++;
    PersistIndexLocked();
    return std::nullopt;
  }
  if (ignore_expired && it->second.IsExpired(now)) {
    g_miss_count++;
    return std::nullopt;
  }
  it->second.last_accessed_at_ms = now;
  it->second.hit_count++;
  g_hit_count++;
  PersistIndexLocked();
  return it->second;
}

std::optional<std::vector<uint8_t>> ReadEntryBytes(
    const std::string& key_or_url,
    bool ignore_expired) {
  EnsureIndexLoaded();
  const std::string key = ResolveKey(key_or_url);
  std::string file_path;
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    auto it = g_entries.find(key);
    const int64_t now = CurrentTimeMs();
    if (it == g_entries.end()) {
      g_miss_count++;
    } else if (!g_file_test(it->second.file_path.c_str(), G_FILE_TEST_EXISTS)) {
      g_total_cached_bytes =
          std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
      g_entries.erase(it);
      g_miss_count++;
      PersistIndexLocked();
    } else if (!ignore_expired || !it->second.IsExpired(now)) {
      it->second.last_accessed_at_ms = now;
      it->second.hit_count++;
      g_hit_count++;
      PersistIndexLocked();
      file_path = it->second.file_path;
    } else {
      g_miss_count++;
    }
  }

  if (file_path.empty()) return std::nullopt;
  gchar* contents = nullptr;
  gsize length = 0;
  if (!g_file_get_contents(file_path.c_str(), &contents, &length, nullptr)) {
    return std::nullopt;
  }
  std::vector<uint8_t> bytes_out(
      reinterpret_cast<const uint8_t*>(contents),
      reinterpret_cast<const uint8_t*>(contents) + length);
  g_free(contents);
  return bytes_out;
}

bool ContainsEntry(const std::string& key_or_url, bool ignore_expired) {
  EnsureIndexLoaded();
  const std::string key = ResolveKey(key_or_url);
  std::lock_guard<std::mutex> lock(g_index_mutex);
  auto it = g_entries.find(key);
  return it != g_entries.end() &&
         g_file_test(it->second.file_path.c_str(), G_FILE_TEST_EXISTS) &&
         (!ignore_expired || !it->second.IsExpired(CurrentTimeMs()));
}

PutOperationResult PutBytesToCache(const std::string& clean_key,
                                   const std::vector<uint8_t>& bytes,
                                   const std::string& url,
                                   const std::string& file_extension,
                                   const std::string& mime_type,
                                   const std::string& tag,
                                   const std::optional<int64_t>& ttl_opt,
                                   bool pinned) {
  PutOperationResult res;
  EnsureIndexLoaded();
  const ConfigSnapshot cfg = ReadConfigSnapshot();

  const std::string ext = InferExtension(url, mime_type, file_extension);
  const std::string stem = SafeFileStem(clean_key);
  const std::string root_dir = GetCacheRootDir(true);
  const std::string dest_path = root_dir + "/" + stem + "." + ext;
  const std::string tmp_path =
      root_dir + "/" + stem + "." + UniqueTempSuffix() + ".put.tmp";
  const gchar* write_ptr =
      bytes.empty() ? "" : reinterpret_cast<const gchar*>(bytes.data());
  GError* write_err = nullptr;
  if (!g_file_set_contents(tmp_path.c_str(), write_ptr, bytes.size(),
                           &write_err) ||
      std::rename(tmp_path.c_str(), dest_path.c_str()) != 0) {
    res.error_code = "PUT_BYTES_FAILED";
    res.error_message =
        write_err ? write_err->message : "Failed writing cache file";
    if (write_err) g_error_free(write_err);
    std::remove(tmp_path.c_str());
    return res;
  }

  const int64_t now = CurrentTimeMs();
  const int64_t ttl_sec = ttl_opt ? *ttl_opt : cfg.default_ttl;
  LinuxCacheRecord rec;
  rec.key = clean_key;
  rec.url = url;
  rec.file_path = dest_path;
  rec.size_bytes = static_cast<int64_t>(bytes.size());
  rec.created_at_ms = now;
  rec.last_accessed_at_ms = now;
  rec.expires_at_ms = now + ttl_sec * 1000LL;
  rec.hit_count = 1;
  rec.tag = tag;
  rec.mime_type = mime_type;
  rec.checksum = ComputeGLibHash(bytes.data(), bytes.size(), "sha256");
  rec.checksum_algorithm = "sha256";
  rec.pinned = pinned;

  UpsertEntry(rec, cfg);
  res.ok = true;
  res.entry = std::move(rec);
  return res;
}

PutOperationResult PutFileToCache(const std::string& clean_key,
                                  const std::string& clean_source,
                                  const std::string& url,
                                  const std::string& file_extension,
                                  const std::string& mime_type,
                                  const std::string& tag,
                                  const std::optional<int64_t>& ttl_opt,
                                  bool pinned) {
  PutOperationResult res;
  EnsureIndexLoaded();
  const ConfigSnapshot cfg = ReadConfigSnapshot();

  struct stat src_st {};
  if (::stat(clean_source.c_str(), &src_st) != 0 || !S_ISREG(src_st.st_mode)) {
    res.error_code = "INVALID_SOURCE";
    res.error_message = "Source file does not exist";
    return res;
  }

  const std::string ext = InferExtension(url, mime_type, file_extension);
  const std::string stem = SafeFileStem(clean_key);
  const std::string root_dir = GetCacheRootDir(true);
  const std::string dest_path = root_dir + "/" + stem + "." + ext;

  struct stat dst_st {};
  const bool same_file = (::stat(dest_path.c_str(), &dst_st) == 0 &&
                          src_st.st_dev == dst_st.st_dev &&
                          src_st.st_ino == dst_st.st_ino);

  int64_t total_len = 0;
  std::string digest_hex;
  if (same_file) {
    digest_hex = ComputeFileHashStreaming(dest_path, "sha256", &total_len);
    if (digest_hex.empty()) {
      res.error_code = "PUT_FILE_FAILED";
      res.error_message = "Failed hashing source file";
      return res;
    }
  } else {
    const int src_fd = ::open(clean_source.c_str(), O_RDONLY);
    if (src_fd < 0) {
      res.error_code = "INVALID_SOURCE";
      res.error_message = "Source file does not exist";
      return res;
    }
    const std::string tmp_path =
        root_dir + "/" + stem + "." + UniqueTempSuffix() + ".put.tmp";
    const int dst_fd =
        ::open(tmp_path.c_str(), O_CREAT | O_TRUNC | O_WRONLY, 0644);
    if (dst_fd < 0) {
      ::close(src_fd);
      res.error_code = "PUT_FILE_FAILED";
      res.error_message = "Failed opening destination";
      return res;
    }

    GChecksum* checksum = g_checksum_new(G_CHECKSUM_SHA256);
    std::vector<uint8_t> buf(kStreamBufferBytes);
    bool copy_ok = true;
    for (;;) {
      const ssize_t n = ::read(src_fd, buf.data(), buf.size());
      if (n > 0) {
        if (!WriteAllAtOffset(dst_fd, buf.data(), static_cast<size_t>(n),
                              total_len)) {
          copy_ok = false;
          break;
        }
        g_checksum_update(checksum, buf.data(), static_cast<gssize>(n));
        total_len += n;
      } else if (n == 0) {
        break;
      } else if (errno == EINTR) {
        continue;
      } else {
        copy_ok = false;
        break;
      }
    }
    ::close(src_fd);
    ::close(dst_fd);

    if (copy_ok && std::rename(tmp_path.c_str(), dest_path.c_str()) == 0) {
      const gchar* digest = g_checksum_get_string(checksum);
      if (digest) digest_hex = digest;
    } else {
      copy_ok = false;
      std::remove(tmp_path.c_str());
    }
    g_checksum_free(checksum);

    if (!copy_ok) {
      res.error_code = "PUT_FILE_FAILED";
      res.error_message = "Failed writing cache file";
      return res;
    }
  }

  const int64_t now = CurrentTimeMs();
  const int64_t ttl_sec = ttl_opt ? *ttl_opt : cfg.default_ttl;
  LinuxCacheRecord rec;
  rec.key = clean_key;
  rec.url = url;
  rec.file_path = dest_path;
  rec.size_bytes = total_len;
  rec.created_at_ms = now;
  rec.last_accessed_at_ms = now;
  rec.expires_at_ms = now + ttl_sec * 1000LL;
  rec.hit_count = 1;
  rec.tag = tag;
  rec.mime_type = mime_type;
  rec.checksum = digest_hex;
  rec.checksum_algorithm = "sha256";
  rec.pinned = pinned;

  UpsertEntry(rec, cfg);
  res.ok = true;
  res.entry = std::move(rec);
  return res;
}

bool SetEntryPinned(const std::string& key_or_url, bool pinned) {
  EnsureIndexLoaded();
  const std::string key = ResolveKey(key_or_url);
  std::lock_guard<std::mutex> lock(g_index_mutex);
  auto it = g_entries.find(key);
  if (it == g_entries.end()) return false;
  it->second.pinned = pinned;
  PersistIndexLocked();
  return true;
}

bool RemoveEntry(const std::string& key_or_url) {
  EnsureIndexLoaded();
  const std::string key = ResolveKey(key_or_url);
  std::string path_to_delete;
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    auto it = g_entries.find(key);
    if (it == g_entries.end()) return false;
    path_to_delete = it->second.file_path;
    g_total_cached_bytes =
        std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
    g_entries.erase(it);
    PersistIndexLocked();
  }
  if (!path_to_delete.empty()) {
    std::remove(path_to_delete.c_str());
  }
  return true;
}

int64_t RemoveEntriesByTag(const std::string& tag) {
  EnsureIndexLoaded();
  std::vector<std::string> paths;
  int64_t count = 0;
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    std::vector<std::string> keys;
    for (const auto& kv : g_entries) {
      if (kv.second.tag == tag) keys.push_back(kv.first);
    }
    paths.reserve(keys.size());
    for (const auto& k : keys) {
      auto it = g_entries.find(k);
      if (it != g_entries.end()) {
        paths.push_back(it->second.file_path);
        g_total_cached_bytes =
            std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
        g_entries.erase(it);
      }
    }
    count = static_cast<int64_t>(keys.size());
    if (count > 0) PersistIndexLocked();
  }
  for (const auto& path : paths) {
    std::remove(path.c_str());
  }
  return count;
}

int64_t RemoveExpiredEntries() {
  EnsureIndexLoaded();
  std::lock_guard<std::mutex> lock(g_index_mutex);
  const int64_t removed = static_cast<int64_t>(RemoveExpiredLocked());
  if (removed > 0) PersistIndexLocked();
  return removed;
}

int64_t TrimCacheToSize(int64_t max_bytes) {
  EnsureIndexLoaded();
  const ConfigSnapshot cfg = ReadConfigSnapshot();
  std::lock_guard<std::mutex> lock(g_index_mutex);
  const int64_t evicted = static_cast<int64_t>(
      EnforceQuotaLocked(max_bytes, cfg.max_entries, cfg.policy, ""));
  if (evicted > 0) PersistIndexLocked();
  return evicted;
}

int64_t ClearAllEntries(bool include_pinned) {
  EnsureIndexLoaded();
  std::vector<std::string> paths;
  int64_t count = 0;
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    std::vector<std::string> keys;
    for (const auto& kv : g_entries) {
      if (include_pinned || !kv.second.pinned) keys.push_back(kv.first);
    }
    paths.reserve(keys.size());
    for (const auto& k : keys) {
      auto it = g_entries.find(k);
      if (it != g_entries.end()) {
        paths.push_back(it->second.file_path);
        g_total_cached_bytes =
            std::max<int64_t>(0, g_total_cached_bytes - it->second.size_bytes);
        g_entries.erase(it);
      }
    }
    count = static_cast<int64_t>(keys.size());
    PersistIndexLocked();
  }
  for (const auto& path : paths) {
    std::remove(path.c_str());
  }
  return count;
}

std::vector<LinuxCacheRecord> ListCacheEntries(
    const std::optional<std::string>& tag_opt,
    bool include_expired) {
  EnsureIndexLoaded();
  const int64_t now = CurrentTimeMs();
  std::vector<LinuxCacheRecord> filtered;
  {
    std::lock_guard<std::mutex> lock(g_index_mutex);
    for (const auto& kv : g_entries) {
      if ((!tag_opt.has_value() || kv.second.tag == *tag_opt) &&
          (include_expired || !kv.second.IsExpired(now))) {
        filtered.push_back(kv.second);
      }
    }
  }
  std::sort(filtered.begin(), filtered.end(),
            [](const LinuxCacheRecord& a, const LinuxCacheRecord& b) {
              return a.last_accessed_at_ms > b.last_accessed_at_ms;
            });
  return filtered;
}

CacheStatsSnapshot CollectCacheStats() {
  EnsureIndexLoaded();
  const ConfigSnapshot cfg = ReadConfigSnapshot();
  CacheStatsSnapshot snap;
  snap.max_bytes = cfg.max_bytes;
  snap.cache_dir = GetCacheRootDir(true);
  const int64_t now = CurrentTimeMs();

  std::lock_guard<std::mutex> lock(g_index_mutex);
  for (const auto& kv : g_entries) {
    snap.total_bytes += kv.second.size_bytes;
    if (kv.second.IsExpired(now)) snap.expired_count++;
    if (kv.second.pinned) snap.pinned_count++;
    const std::string t = kv.second.tag.empty() ? "untagged" : kv.second.tag;
    snap.bytes_by_tag[t] += kv.second.size_bytes;
  }
  g_total_cached_bytes = snap.total_bytes;
  snap.total_entries = static_cast<int64_t>(g_entries.size());
  snap.hits = g_hit_count;
  snap.misses = g_miss_count;
  snap.evictions = g_eviction_count;
  return snap;
}

int64_t CleanupExpiredPartialFiles(const std::string& root_dir,
                                   const std::set<std::string>& active_keys) {
  DIR* dir = ::opendir(root_dir.c_str());
  if (dir == nullptr) return 0;

  std::vector<std::string> names;
  struct dirent* ent = nullptr;
  while ((ent = ::readdir(dir)) != nullptr) {
    names.emplace_back(ent->d_name);
  }
  ::closedir(dir);

  std::set<std::string> active_stems;
  for (const auto& k : active_keys) {
    active_stems.insert(k);
    active_stems.insert(SafeFileStem(k));
  }

  const int64_t now = CurrentTimeMs();
  std::set<std::string> valid_meta_stems;
  std::set<std::string> cleaned_stems;

  for (const auto& name : names) {
    if (!EndsWith(name, ".partial.meta")) continue;
    const std::string stem = name.substr(0, name.size() - 13);
    if (stem.empty()) continue;
    const std::string full_meta = root_dir + "/" + name;
    auto cp = LoadPartialCheckpoint(full_meta);
    const bool is_active =
        active_stems.find(stem) != active_stems.end() ||
        (cp.has_value() && active_keys.find(cp->key) != active_keys.end());
    if (is_active) {
      valid_meta_stems.insert(stem);
      continue;
    }
    const std::string partial_path = root_dir + "/" + stem + ".partial";
    if (!cp.has_value() || cp->IsExpired(now) ||
        GetFileSizeBytes(partial_path) != cp->total_bytes) {
      std::lock_guard<std::mutex> lock(g_meta_io_mutex);
      std::remove(partial_path.c_str());
      std::remove(full_meta.c_str());
      cleaned_stems.insert(stem);
    } else {
      valid_meta_stems.insert(stem);
    }
  }

  for (const auto& name : names) {
    if (EndsWith(name, ".partial")) {
      const std::string stem = name.substr(0, name.size() - 8);
      if (!stem.empty() && active_stems.find(stem) == active_stems.end() &&
          valid_meta_stems.find(stem) == valid_meta_stems.end()) {
        std::remove((root_dir + "/" + name).c_str());
        cleaned_stems.insert(stem);
      }
    } else if (EndsWith(name, ".tmp") &&
               name.find(".partial.meta") != std::string::npos) {
      const std::string stem = name.substr(0, name.find(".partial.meta"));
      if (!stem.empty() && active_stems.find(stem) == active_stems.end()) {
        std::remove((root_dir + "/" + name).c_str());
        if (valid_meta_stems.find(stem) == valid_meta_stems.end()) {
          cleaned_stems.insert(stem);
        }
      }
    }
  }

  return static_cast<int64_t>(cleaned_stems.size());
}

std::vector<PartialCheckpoint> ListIncompleteDownloads(
    const std::string& root_dir,
    const std::set<std::string>& active_keys) {
  CleanupExpiredPartialFiles(root_dir, active_keys);

  const int64_t now = CurrentTimeMs();
  std::vector<PartialCheckpoint> items;
  DIR* dir = ::opendir(root_dir.c_str());
  if (dir != nullptr) {
    struct dirent* ent = nullptr;
    while ((ent = ::readdir(dir)) != nullptr) {
      const std::string name(ent->d_name);
      if (!EndsWith(name, ".partial.meta")) continue;
      const std::string stem = name.substr(0, name.size() - 13);
      const std::string full_meta = root_dir + "/" + name;
      auto cp = LoadPartialCheckpoint(full_meta);
      if (!cp.has_value()) continue;
      const std::string partial_path = root_dir + "/" + stem + ".partial";
      if (cp->IsExpired(now) ||
          GetFileSizeBytes(partial_path) != cp->total_bytes) {
        if (active_keys.find(cp->key) == active_keys.end()) {
          DeletePartialFiles(root_dir, cp->key);
        }
        continue;
      }
      items.push_back(std::move(*cp));
    }
    ::closedir(dir);
  }

  std::sort(items.begin(), items.end(),
            [](const PartialCheckpoint& a, const PartialCheckpoint& b) {
              return a.updated_at_ms > b.updated_at_ms;
            });
  return items;
}

int64_t ClearIncompleteDownloads(const std::string& root_dir,
                                 const std::set<std::string>& active_keys) {
  std::set<std::string> active_stems;
  for (const auto& k : active_keys) {
    active_stems.insert(k);
    active_stems.insert(SafeFileStem(k));
  }

  std::set<std::string> stems_to_clean;
  std::vector<std::string> tmp_files_to_remove;
  DIR* dir = ::opendir(root_dir.c_str());
  if (dir != nullptr) {
    struct dirent* ent = nullptr;
    while ((ent = ::readdir(dir)) != nullptr) {
      const std::string name(ent->d_name);
      std::string stem;
      bool is_tmp = false;
      if (EndsWith(name, ".partial.meta")) {
        stem = name.substr(0, name.size() - 13);
      } else if (EndsWith(name, ".partial")) {
        stem = name.substr(0, name.size() - 8);
      } else if (EndsWith(name, ".tmp") &&
                 name.find(".partial.meta") != std::string::npos) {
        stem = name.substr(0, name.find(".partial.meta"));
        is_tmp = true;
      } else {
        continue;
      }
      if (!stem.empty() && active_stems.find(stem) == active_stems.end()) {
        stems_to_clean.insert(stem);
        if (is_tmp) tmp_files_to_remove.push_back(root_dir + "/" + name);
      }
    }
    ::closedir(dir);
  }

  {
    std::lock_guard<std::mutex> lock(g_meta_io_mutex);
    for (const auto& stem : stems_to_clean) {
      std::remove((root_dir + "/" + stem + ".partial").c_str());
      std::remove((root_dir + "/" + stem + ".partial.meta").c_str());
      std::remove((root_dir + "/" + stem + ".partial.meta.tmp").c_str());
    }
    for (const auto& tmp : tmp_files_to_remove) {
      std::remove(tmp.c_str());
    }
  }
  return static_cast<int64_t>(stems_to_clean.size());
}

}  // namespace xue_hua_cache
