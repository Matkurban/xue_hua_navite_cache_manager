#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "cache_storage_index.h"
#include "cache_utils.h"

#include <windows.h>
#include <objbase.h>
#include <shlobj.h>

#include <algorithm>
#include <climits>
#include <filesystem>
#include <fstream>
#include <set>
#include <sstream>

namespace fs = std::filesystem;

namespace xue_hua_navite_cache_manager {

namespace {
constexpr int64_t kIndexFlushDebounceMs = 600;

bool EndsWith(const std::string& value, const std::string& suffix) {
  return value.size() > suffix.size() &&
         value.compare(value.size() - suffix.size(), suffix.size(), suffix) ==
             0;
}

int ClampInt64ToInt(int64_t value, int min_val) {
  const int64_t clamped = std::min<int64_t>(
      std::max<int64_t>(static_cast<int64_t>(min_val), value),
      static_cast<int64_t>(INT_MAX));
  return static_cast<int>(clamped);
}
}  // namespace

CacheStorageIndex::CacheStorageIndex(ActiveKeyChecker is_key_active)
    : is_key_active_(std::move(is_key_active)) {
  persist_thread_ = std::thread([this]() { IndexFlushLoop(); });
}

CacheStorageIndex::~CacheStorageIndex() {
  {
    std::lock_guard<std::mutex> lock(persist_mutex_);
    persist_stopping_ = true;
    persist_scheduled_ = true;
    persist_deadline_ = std::chrono::steady_clock::now();
  }
  persist_cv_.notify_all();
  if (persist_thread_.joinable()) persist_thread_.join();
}

CacheConfig CacheStorageIndex::GetConfig() const {
  std::lock_guard<std::mutex> lock(config_mutex_);
  return config_;
}

void CacheStorageIndex::ApplyConfig(const WireCacheManagerConfig& wire,
                                    int* out_max_concurrent_downloads,
                                    int* out_max_total_connections) {
  std::string prev_subdir;
  std::string next_subdir;
  CacheConfig snap;
  std::map<std::string, std::string> next_headers =
      ExtractStringMap(wire.default_headers());

  {
    std::lock_guard<std::mutex> lock(config_mutex_);
    prev_subdir = config_.cache_subdirectory;
    config_.max_disk_cache_bytes =
        std::max<int64_t>(1, wire.max_disk_cache_bytes());
    config_.max_entries = ClampInt64ToInt(wire.max_entries(), 1);
    config_.default_ttl_seconds =
        std::max<int64_t>(0, wire.default_ttl_seconds());
    config_.eviction_policy = EvictionPolicyToString(wire.eviction_policy());
    const std::string trimmed_subdir = TrimAscii(wire.cache_subdirectory());
    next_subdir = trimmed_subdir.empty()
                      ? prev_subdir
                      : SanitizeCacheSubdirectory(trimmed_subdir);
    config_.max_concurrent_downloads =
        ClampInt64ToInt(wire.max_concurrent_downloads(), 1);
    config_.connect_timeout_ms = ClampInt64ToInt(wire.connect_timeout_ms(), 1);
    config_.read_timeout_ms = ClampInt64ToInt(wire.read_timeout_ms(), 1);
    config_.default_headers = std::move(next_headers);
    config_.respect_http_cache_headers = wire.respect_http_cache_headers();
    config_.auto_trim_on_write = wire.auto_trim_on_write();

    config_.enable_chunked_download = wire.enable_chunked_download();
    config_.chunk_download_threads =
        ClampInt64ToInt(wire.chunk_download_threads(), 1);
    config_.min_chunked_download_bytes =
        std::max<int64_t>(1, wire.min_chunked_download_bytes());
    config_.chunk_size_bytes =
        std::max<int64_t>(64LL * 1024LL, wire.chunk_size_bytes());
    config_.enable_resumable_download = wire.enable_resumable_download();
    config_.max_chunk_retries = ClampInt64ToInt(wire.max_chunk_retries(), 0);
    config_.chunk_retry_delay_ms =
        std::max<int64_t>(0, wire.chunk_retry_delay_ms());
    config_.incomplete_download_ttl_seconds =
        std::max<int64_t>(0, wire.incomplete_download_ttl_seconds());
    config_.max_total_download_connections =
        ClampInt64ToInt(wire.max_total_download_connections(), 1);
    snap = config_;
  }

  if (out_max_concurrent_downloads) {
    *out_max_concurrent_downloads = snap.max_concurrent_downloads;
  }
  if (out_max_total_connections) {
    *out_max_total_connections = snap.max_total_download_connections;
  }

  if (prev_subdir != next_subdir) {
    FlushIndexSnapshot(prev_subdir);
    {
      std::lock_guard<std::mutex> cfg_lock(config_mutex_);
      std::lock_guard<std::mutex> idx_lock(index_mutex_);
      config_.cache_subdirectory = next_subdir;
      index_dirty_.store(false, std::memory_order_release);
      index_loaded_ = false;
      entries_.clear();
      total_cached_bytes_ = 0;
      hit_count_ = 0;
      miss_count_ = 0;
      eviction_count_ = 0;
    }
  }

  EnsureIndexLoaded();

  if (snap.auto_trim_on_write) {
    std::lock_guard<std::mutex> lock(index_mutex_);
    const int evicted =
        EnforceQuotaLocked(snap.max_disk_cache_bytes, snap.max_entries,
                           snap.eviction_policy, "");
    if (evicted > 0) ScheduleIndexFlush();
  }
}

std::string CacheStorageIndex::ResolveCacheRootPath(
    const std::string& subdirectory) const {
  const std::string safe_subdir = SanitizeCacheSubdirectory(subdirectory);
  PWSTR path_tmp = nullptr;
  fs::path base_path;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                     &path_tmp))) {
    base_path =
        fs::path(path_tmp) / L"Temp" / fs::path(Utf8ToWide(safe_subdir));
    CoTaskMemFree(path_tmp);
  } else {
    std::error_code ec;
    base_path = fs::temp_directory_path(ec) / fs::path(Utf8ToWide(safe_subdir));
  }
  return WideToUtf8(base_path.wstring());
}

std::string CacheStorageIndex::GetCacheRootDir(bool create_if_missing) const {
  std::string subdir;
  {
    std::lock_guard<std::mutex> lock(config_mutex_);
    subdir = config_.cache_subdirectory;
  }
  const std::string root = ResolveCacheRootPath(subdir);
  if (create_if_missing && !root.empty()) {
    std::error_code ec;
    fs::create_directories(fs::path(Utf8ToWide(root)), ec);
  }
  return root;
}

std::string CacheStorageIndex::GetIndexFilePath(
    const std::string& subdirectory) const {
  std::string root = subdirectory.empty() ? GetCacheRootDir(false)
                                          : ResolveCacheRootPath(subdirectory);
  fs::path p = fs::path(Utf8ToWide(root)) / L"cache_index_v1.tsv";
  return WideToUtf8(p.wstring());
}

std::string CacheStorageIndex::GetPartialFilePath(
    const std::string& key) const {
  fs::path p = fs::path(Utf8ToWide(GetCacheRootDir(true))) /
               Utf8ToWide(SafeFileStem(key) + ".partial");
  return WideToUtf8(p.wstring());
}

std::string CacheStorageIndex::GetPartialMetaFilePath(
    const std::string& key) const {
  fs::path p = fs::path(Utf8ToWide(GetCacheRootDir(true))) /
               Utf8ToWide(SafeFileStem(key) + ".partial.meta");
  return WideToUtf8(p.wstring());
}

bool CacheStorageIndex::WritePartialMetaAtomic(
    const PartialDownloadMeta& meta) const {
  std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
  const std::string meta_path = GetPartialMetaFilePath(meta.key);
  const std::string tmp_path = meta_path + "." + UniqueTempSuffix() + ".tmp";
  const std::wstring tmp_w = Utf8ToWide(tmp_path);
  bool wrote = false;
  {
    std::ofstream out(fs::path(tmp_w), std::ios::trunc);
    if (out.is_open()) {
      out << "v1\t" << SanitizeTsvField(meta.key) << "\t"
          << SanitizeTsvField(meta.url) << "\t" << meta.total_bytes << "\t"
          << SanitizeTsvField(meta.content_type) << "\t"
          << SanitizeTsvField(meta.etag) << "\t"
          << SanitizeTsvField(meta.last_modified) << "\t"
          << SanitizeTsvField(meta.cache_control) << "\t" << meta.updated_at_ms
          << "\t" << meta.expires_at_ms << "\n";
      for (const auto& c : meta.chunks) {
        out << c.index << "\t" << c.start << "\t" << c.end << "\t"
            << c.downloaded << "\n";
      }
      out.flush();
      out.close();
      wrote = static_cast<bool>(out);
    }
  }
  if (!wrote) {
    DeleteFileW(tmp_w.c_str());
    return false;
  }
  const std::wstring dst_w = Utf8ToWide(meta_path);
  if (!MoveFileExW(tmp_w.c_str(), dst_w.c_str(),
                   MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    DeleteFileW(tmp_w.c_str());
    return false;
  }
  return true;
}

std::optional<PartialDownloadMeta> CacheStorageIndex::ReadPartialMetaAtPath(
    const std::string& meta_path) const {
  std::ifstream in(fs::path(Utf8ToWide(meta_path)));
  if (!in.is_open()) return std::nullopt;
  std::string header;
  if (!std::getline(in, header)) return std::nullopt;
  const auto parts = SplitTabLine(header);
  if (parts.size() < 10 || parts[0] != "v1") return std::nullopt;
  try {
    PartialDownloadMeta meta;
    meta.key = parts[1];
    meta.url = parts[2];
    meta.total_bytes = std::stoll(parts[3]);
    meta.content_type = parts[4];
    meta.etag = parts[5];
    meta.last_modified = parts[6];
    meta.cache_control = parts[7];
    meta.updated_at_ms = std::stoll(parts[8]);
    meta.expires_at_ms = std::stoll(parts[9]);
    std::string line;
    while (std::getline(in, line)) {
      if (line.empty()) continue;
      const auto cp = SplitTabLine(line);
      if (cp.size() >= 4) {
        ChunkMeta c;
        c.index = std::stoi(cp[0]);
        c.start = std::stoll(cp[1]);
        c.end = std::stoll(cp[2]);
        c.downloaded = std::stoll(cp[3]);
        meta.chunks.push_back(c);
      }
    }
    if (meta.key.empty() || meta.total_bytes <= 0 || meta.chunks.empty()) {
      return std::nullopt;
    }
    return meta;
  } catch (...) {
    return std::nullopt;
  }
}

std::optional<PartialDownloadMeta> CacheStorageIndex::ReadPartialMeta(
    const std::string& key) const {
  std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
  return ReadPartialMetaAtPath(GetPartialMetaFilePath(key));
}

void CacheStorageIndex::DeletePartialFiles(const std::string& key) const {
  std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
  std::error_code ec;
  fs::remove(fs::path(Utf8ToWide(GetPartialFilePath(key))), ec);
  fs::remove(fs::path(Utf8ToWide(GetPartialMetaFilePath(key))), ec);
  fs::remove(fs::path(Utf8ToWide(GetPartialMetaFilePath(key) + ".tmp")), ec);
}

int CacheStorageIndex::CleanupExpiredPartialFiles() {
  const std::string root = GetCacheRootDir(false);
  if (root.empty()) return 0;
  int64_t ttl_ms = 24LL * 3600LL * 1000LL;
  {
    std::lock_guard<std::mutex> lock(config_mutex_);
    ttl_ms = config_.incomplete_download_ttl_seconds * 1000LL;
  }
  const int64_t now = CurrentTimeMs();
  int removed = 0;
  std::error_code ec;
  const fs::path root_p(Utf8ToWide(root));
  if (!fs::exists(root_p, ec)) return 0;

  std::set<std::string> valid_meta_stems;
  for (const auto& entry : fs::directory_iterator(root_p, ec)) {
    if (!entry.is_regular_file(ec)) continue;
    const std::string name = WideToUtf8(entry.path().filename().wstring());
    if (!EndsWith(name, ".partial.meta")) continue;
    const std::string stem = name.substr(0, name.size() - 13);
    std::optional<PartialDownloadMeta> meta;
    {
      std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
      meta = ReadPartialMetaAtPath(WideToUtf8(entry.path().wstring()));
    }
    const bool active =
        (is_key_active_ && is_key_active_(stem)) ||
        (meta.has_value() && is_key_active_ && is_key_active_(meta->key));
    if (active) {
      valid_meta_stems.insert(stem);
      continue;
    }
    const fs::path partial_p = root_p / Utf8ToWide(stem + ".partial");
    const bool file_ok =
        meta.has_value() && fs::exists(partial_p, ec) &&
        static_cast<int64_t>(fs::file_size(partial_p, ec)) == meta->total_bytes;
    const bool expired =
        !meta.has_value() || !file_ok ||
        (meta->expires_at_ms > 0 && now > meta->expires_at_ms) ||
        (ttl_ms >= 0 && (now - meta->updated_at_ms) > ttl_ms);
    if (expired) {
      std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
      fs::remove(partial_p, ec);
      fs::remove(entry.path(), ec);
      removed++;
    } else {
      valid_meta_stems.insert(stem);
    }
  }

  // 清理无对应 .meta 的非活跃孤立 .partial 与 .partial.meta*.tmp
  for (const auto& entry : fs::directory_iterator(root_p, ec)) {
    if (!entry.is_regular_file(ec)) continue;
    const std::string name = WideToUtf8(entry.path().filename().wstring());
    if (EndsWith(name, ".partial")) {
      const std::string stem = name.substr(0, name.size() - 8);
      if ((!is_key_active_ || !is_key_active_(stem)) &&
          valid_meta_stems.find(stem) == valid_meta_stems.end()) {
        if (fs::remove(entry.path(), ec)) removed++;
      }
    } else if (EndsWith(name, ".tmp") &&
               name.find(".partial.meta") != std::string::npos) {
      const size_t pos = name.find(".partial.meta");
      const std::string stem = name.substr(0, pos);
      if (!is_key_active_ || !is_key_active_(stem)) {
        if (fs::remove(entry.path(), ec)) removed++;
      }
    }
  }
  return removed;
}

std::vector<PartialDownloadMeta> CacheStorageIndex::ListIncompleteDownloads() {
  EnsureIndexLoaded();
  CleanupExpiredPartialFiles();
  const std::string root = GetCacheRootDir(false);
  std::vector<PartialDownloadMeta> metas;
  std::error_code ec;
  const fs::path root_p(Utf8ToWide(root));
  if (fs::exists(root_p, ec)) {
    for (const auto& entry : fs::directory_iterator(root_p, ec)) {
      if (!entry.is_regular_file(ec)) continue;
      const std::string name = WideToUtf8(entry.path().filename().wstring());
      if (!EndsWith(name, ".partial.meta")) continue;
      const std::string stem = name.substr(0, name.size() - 13);
      std::optional<PartialDownloadMeta> meta;
      {
        std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
        meta = ReadPartialMetaAtPath(WideToUtf8(entry.path().wstring()));
      }
      const fs::path partial_p = root_p / Utf8ToWide(stem + ".partial");
      if (meta.has_value() && fs::exists(partial_p, ec) &&
          static_cast<int64_t>(fs::file_size(partial_p, ec)) ==
              meta->total_bytes) {
        metas.push_back(std::move(*meta));
      }
    }
  }
  std::sort(metas.begin(), metas.end(),
            [](const PartialDownloadMeta& a, const PartialDownloadMeta& b) {
              return a.updated_at_ms > b.updated_at_ms;
            });
  return metas;
}

int64_t CacheStorageIndex::ClearIncompleteDownloads() {
  EnsureIndexLoaded();
  const std::string root = GetCacheRootDir(false);
  std::error_code ec;
  const fs::path root_p(Utf8ToWide(root));
  if (!fs::exists(root_p, ec)) return 0;

  std::set<std::string> stems_to_clean;
  std::set<std::string> active_stems;
  for (const auto& entry : fs::directory_iterator(root_p, ec)) {
    if (!entry.is_regular_file(ec)) continue;
    const std::string name = WideToUtf8(entry.path().filename().wstring());
    if (!EndsWith(name, ".partial.meta")) continue;
    const std::string stem = name.substr(0, name.size() - 13);
    std::optional<PartialDownloadMeta> meta;
    {
      std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
      meta = ReadPartialMetaAtPath(WideToUtf8(entry.path().wstring()));
    }
    if ((is_key_active_ && is_key_active_(stem)) ||
        (meta.has_value() && is_key_active_ && is_key_active_(meta->key))) {
      active_stems.insert(stem);
    } else {
      stems_to_clean.insert(stem);
    }
  }

  for (const auto& entry : fs::directory_iterator(root_p, ec)) {
    if (!entry.is_regular_file(ec)) continue;
    const std::string name = WideToUtf8(entry.path().filename().wstring());
    std::string stem;
    if (EndsWith(name, ".partial")) {
      stem = name.substr(0, name.size() - 8);
    } else if (EndsWith(name, ".tmp") &&
               name.find(".partial.meta") != std::string::npos) {
      stem = name.substr(0, name.find(".partial.meta"));
    } else {
      continue;
    }
    if (active_stems.find(stem) == active_stems.end() &&
        (!is_key_active_ || !is_key_active_(stem))) {
      stems_to_clean.insert(stem);
    }
  }

  int64_t removed = 0;
  {
    std::lock_guard<std::mutex> io_lock(meta_io_mutex_);
    for (const auto& stem : stems_to_clean) {
      fs::remove(root_p / Utf8ToWide(stem + ".partial"), ec);
      fs::remove(root_p / Utf8ToWide(stem + ".partial.meta"), ec);
      fs::remove(root_p / Utf8ToWide(stem + ".partial.meta.tmp"), ec);
      removed++;
    }
    for (const auto& entry : fs::directory_iterator(root_p, ec)) {
      if (!entry.is_regular_file(ec)) continue;
      const std::string name = WideToUtf8(entry.path().filename().wstring());
      if (EndsWith(name, ".tmp") &&
          name.find(".partial.meta") != std::string::npos) {
        const std::string stem = name.substr(0, name.find(".partial.meta"));
        if (stems_to_clean.find(stem) != stems_to_clean.end()) {
          fs::remove(entry.path(), ec);
        }
      }
    }
  }
  return removed;
}

void CacheStorageIndex::EnsureIndexLoaded() {
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    if (index_loaded_) return;
  }

  const std::string index_path = GetIndexFilePath();
  std::map<std::string, CacheRecord> loaded_entries;
  int64_t loaded_total_bytes = 0;
  int64_t loaded_hit = 0;
  int64_t loaded_miss = 0;
  int64_t loaded_eviction = 0;

  std::ifstream in(fs::path(Utf8ToWide(index_path)));
  if (in.is_open()) {
    std::string line;
    if (std::getline(in, line)) {
      std::istringstream header_ss(line);
      header_ss >> loaded_hit >> loaded_miss >> loaded_eviction;
    }
    while (std::getline(in, line)) {
      if (line.empty()) continue;
      const auto parts = SplitTabLine(line);
      if (parts.size() >= 15) {
        try {
          CacheRecord rec;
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

          std::error_code ec;
          if (!rec.key.empty() &&
              fs::exists(fs::path(Utf8ToWide(rec.file_path)), ec)) {
            loaded_entries[rec.key] = rec;
            loaded_total_bytes += rec.size_bytes;
          }
        } catch (...) {
        }
      }
    }
  }

  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    if (index_loaded_) return;
    index_loaded_ = true;
    entries_ = std::move(loaded_entries);
    total_cached_bytes_ = loaded_total_bytes;
    hit_count_ = loaded_hit;
    miss_count_ = loaded_miss;
    eviction_count_ = loaded_eviction;
  }
  CleanupExpiredPartialFiles();
}

void CacheStorageIndex::ScheduleIndexFlush() {
  index_dirty_.store(true, std::memory_order_release);
  {
    std::lock_guard<std::mutex> lock(persist_mutex_);
    persist_deadline_ = std::chrono::steady_clock::now() +
                        std::chrono::milliseconds(kIndexFlushDebounceMs);
    persist_scheduled_ = true;
  }
  persist_cv_.notify_one();
}

void CacheStorageIndex::IndexFlushLoop() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool com_ready = SUCCEEDED(com_hr);
  std::unique_lock<std::mutex> lock(persist_mutex_);
  while (!persist_stopping_) {
    if (!persist_scheduled_) {
      persist_cv_.wait(lock, [this]() {
        return persist_stopping_ || persist_scheduled_;
      });
      continue;
    }
    const auto deadline = persist_deadline_;
    persist_cv_.wait_until(lock, deadline, [this, deadline]() {
      return persist_stopping_ || persist_deadline_ != deadline;
    });
    if (persist_stopping_) break;
    if (std::chrono::steady_clock::now() < persist_deadline_) continue;
    persist_scheduled_ = false;
    lock.unlock();
    FlushIndexSnapshot();
    lock.lock();
  }
  lock.unlock();
  FlushIndexSnapshot();
  if (com_ready) CoUninitialize();
}

void CacheStorageIndex::FlushIndexSnapshot(const std::string& override_subdir) {
  std::lock_guard<std::mutex> flush_lock(flush_io_mutex_);
  if (!index_dirty_.load(std::memory_order_acquire)) return;

  std::string target_subdir = override_subdir;
  if (target_subdir.empty()) {
    std::lock_guard<std::mutex> lock(config_mutex_);
    target_subdir = config_.cache_subdirectory;
  }
  const std::string root_dir = ResolveCacheRootPath(target_subdir);
  const fs::path root_path(Utf8ToWide(root_dir));
  const fs::path index_fs_path = root_path / L"cache_index_v1.tsv";
  const std::string index_path = WideToUtf8(index_fs_path.wstring());

  struct Snapshot {
    int64_t hit = 0;
    int64_t miss = 0;
    int64_t eviction = 0;
    std::vector<CacheRecord> entries;
  } snap;
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    if (!index_dirty_.exchange(false, std::memory_order_acq_rel)) return;
    snap.hit = hit_count_;
    snap.miss = miss_count_;
    snap.eviction = eviction_count_;
    snap.entries.reserve(entries_.size());
    for (const auto& kv : entries_) snap.entries.push_back(kv.second);
  }
  if (index_path.empty()) {
    index_dirty_.store(true, std::memory_order_release);
    return;
  }

  std::error_code ec;
  fs::create_directories(root_path, ec);

  const std::string tmp_path = index_path + "." + UniqueTempSuffix() + ".tmp";
  const std::wstring tmp_wide = Utf8ToWide(tmp_path);
  bool wrote = false;
  {
    std::ofstream out(fs::path(tmp_wide), std::ios::trunc);
    if (out.is_open()) {
      out << snap.hit << " " << snap.miss << " " << snap.eviction << "\n";
      for (const auto& r : snap.entries) {
        out << SanitizeTsvField(r.key) << "\t" << SanitizeTsvField(r.url)
            << "\t" << SanitizeTsvField(r.file_path) << "\t" << r.size_bytes
            << "\t" << r.created_at_ms << "\t" << r.last_accessed_at_ms << "\t"
            << r.expires_at_ms << "\t" << r.hit_count << "\t"
            << SanitizeTsvField(r.tag) << "\t" << SanitizeTsvField(r.mime_type)
            << "\t" << SanitizeTsvField(r.etag) << "\t"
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
  if (!wrote) {
    DeleteFileW(tmp_wide.c_str());
    index_dirty_.store(true, std::memory_order_release);
    return;
  }
  const std::wstring dest_wide = Utf8ToWide(index_path);
  if (!MoveFileExW(tmp_wide.c_str(), dest_wide.c_str(),
                   MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    DeleteFileW(tmp_wide.c_str());
    index_dirty_.store(true, std::memory_order_release);
  }
}

std::string CacheStorageIndex::ResolveKey(const std::string& key_or_url,
                                          const std::string& custom_key) {
  const std::string trimmed_custom = TrimAscii(custom_key);
  if (!trimmed_custom.empty()) return trimmed_custom;
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    if (entries_.find(key_or_url) != entries_.end()) return key_or_url;
  }
  return ComputeBCryptHash(reinterpret_cast<const uint8_t*>(key_or_url.data()),
                           key_or_url.size(), "sha256");
}

bool CacheStorageIndex::TryServeFreshCache(const std::string& key,
                                           const std::string& tag,
                                           bool pinned,
                                           int64_t start_ms,
                                           WireCacheFetchResult* out_result) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  std::error_code ec;
  if (it == entries_.end() ||
      !fs::exists(fs::path(Utf8ToWide(it->second.file_path)), ec) ||
      it->second.IsExpired(start_ms)) {
    return false;
  }
  it->second.last_accessed_at_ms = start_ms;
  it->second.hit_count += 1;
  if (!tag.empty()) it->second.tag = tag;
  if (pinned) it->second.pinned = true;
  hit_count_++;
  ScheduleIndexFlush();

  const WireCacheEntry entry_wire = it->second.ToWireEntry();
  *out_result = WireCacheFetchResult(&entry_wire,
                                     WireCacheResultSource::kCacheHit, nullptr,
                                     CurrentTimeMs() - start_ms, false, false,
                                     1, 1);
  return true;
}

bool CacheStorageIndex::LookupExistingOrRecordMiss(
    const std::string& key,
    bool force_refresh,
    const std::string& tag,
    bool pinned,
    int64_t start_ms,
    WireCacheFetchResult* out_fresh_hit,
    CacheRecord* out_existing) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  std::error_code ec;
  if (it != entries_.end() &&
      fs::exists(fs::path(Utf8ToWide(it->second.file_path)), ec)) {
    if (!force_refresh && !it->second.IsExpired(start_ms)) {
      it->second.last_accessed_at_ms = start_ms;
      it->second.hit_count += 1;
      if (!tag.empty()) it->second.tag = tag;
      if (pinned) it->second.pinned = true;
      hit_count_++;
      ScheduleIndexFlush();
      const WireCacheEntry entry_wire = it->second.ToWireEntry();
      *out_fresh_hit = WireCacheFetchResult(
          &entry_wire, WireCacheResultSource::kCacheHit, nullptr,
          CurrentTimeMs() - start_ms, false, false, 1, 1);
      return true;
    }
    if (out_existing) *out_existing = it->second;
  }
  miss_count_++;
  return false;
}

std::optional<WireCacheEntry> CacheStorageIndex::UpdateAfter304(
    const std::string& key,
    const CacheRecord& existing,
    int64_t now,
    int64_t ttl_sec,
    const std::string& new_etag,
    const std::string& new_last_mod,
    const std::string& tag,
    bool pinned) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  CacheRecord refreshed = (it != entries_.end()) ? it->second : existing;
  std::error_code ec;
  if (!fs::exists(fs::path(Utf8ToWide(refreshed.file_path)), ec)) {
    if (it != entries_.end()) {
      total_cached_bytes_ =
          std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
      entries_.erase(it);
      ScheduleIndexFlush();
    }
    return std::nullopt;
  }
  refreshed.last_accessed_at_ms = now;
  refreshed.expires_at_ms = now + ttl_sec * 1000LL;
  refreshed.hit_count += 1;
  if (!new_etag.empty()) refreshed.etag = new_etag;
  if (!new_last_mod.empty()) refreshed.last_modified = new_last_mod;
  if (!tag.empty()) refreshed.tag = tag;
  if (pinned) refreshed.pinned = true;
  if (it == entries_.end()) {
    total_cached_bytes_ += refreshed.size_bytes;
  }
  entries_[key] = refreshed;
  hit_count_++;
  ScheduleIndexFlush();
  return refreshed.ToWireEntry();
}

WireCacheEntry CacheStorageIndex::PutRecord(const CacheRecord& record,
                                            bool auto_trim) {
  const CacheConfig cfg = GetConfig();
  std::string stale_path;
  WireCacheEntry wire_entry(record.ToWireEntry());
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    auto prev = entries_.find(record.key);
    if (prev != entries_.end()) {
      total_cached_bytes_ =
          std::max<int64_t>(0, total_cached_bytes_ - prev->second.size_bytes);
      if (prev->second.file_path != record.file_path) {
        stale_path = prev->second.file_path;
      }
    }
    entries_[record.key] = record;
    total_cached_bytes_ += record.size_bytes;
    if (auto_trim) {
      EnforceQuotaLocked(cfg.max_disk_cache_bytes, cfg.max_entries,
                         cfg.eviction_policy, record.key);
    }
    ScheduleIndexFlush();
  }
  if (!stale_path.empty()) {
    std::error_code ec;
    fs::remove(fs::path(Utf8ToWide(stale_path)), ec);
  }
  return wire_entry;
}

std::optional<WireCacheEntry> CacheStorageIndex::GetFileFromCache(
    const std::string& key,
    bool ignore_expired) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  if (it == entries_.end()) {
    miss_count_++;
    return std::nullopt;
  }
  std::error_code ec;
  if (!fs::exists(fs::path(Utf8ToWide(it->second.file_path)), ec)) {
    total_cached_bytes_ =
        std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
    entries_.erase(it);
    miss_count_++;
    ScheduleIndexFlush();
    return std::nullopt;
  }
  const int64_t now = CurrentTimeMs();
  if (ignore_expired && it->second.IsExpired(now)) {
    miss_count_++;
    return std::nullopt;
  }
  it->second.last_accessed_at_ms = now;
  it->second.hit_count++;
  hit_count_++;
  ScheduleIndexFlush();
  return it->second.ToWireEntry();
}

std::string CacheStorageIndex::GetReadableFilePath(const std::string& key,
                                                   bool ignore_expired) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  const int64_t now = CurrentTimeMs();
  std::error_code ec;
  if (it == entries_.end()) {
    miss_count_++;
    return "";
  }
  if (!fs::exists(fs::path(Utf8ToWide(it->second.file_path)), ec)) {
    total_cached_bytes_ =
        std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
    entries_.erase(it);
    miss_count_++;
    ScheduleIndexFlush();
    return "";
  }
  if (!ignore_expired || !it->second.IsExpired(now)) {
    it->second.last_accessed_at_ms = now;
    it->second.hit_count++;
    hit_count_++;
    ScheduleIndexFlush();
    return it->second.file_path;
  }
  miss_count_++;
  return "";
}

bool CacheStorageIndex::ContainsKey(const std::string& key,
                                    bool ignore_expired) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  std::error_code ec;
  if (it != entries_.end() &&
      fs::exists(fs::path(Utf8ToWide(it->second.file_path)), ec)) {
    return !ignore_expired || !it->second.IsExpired(CurrentTimeMs());
  }
  return false;
}

bool CacheStorageIndex::SetPinned(const std::string& key, bool pinned) {
  std::lock_guard<std::mutex> lock(index_mutex_);
  auto it = entries_.find(key);
  if (it == entries_.end()) return false;
  it->second.pinned = pinned;
  ScheduleIndexFlush();
  return true;
}

bool CacheStorageIndex::RemoveFile(const std::string& key) {
  std::string path_to_delete;
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    auto it = entries_.find(key);
    if (it == entries_.end()) return false;
    path_to_delete = it->second.file_path;
    total_cached_bytes_ =
        std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
    entries_.erase(it);
    ScheduleIndexFlush();
  }
  if (!path_to_delete.empty()) {
    std::error_code ec;
    fs::remove(fs::path(Utf8ToWide(path_to_delete)), ec);
  }
  return true;
}

int64_t CacheStorageIndex::RemoveByTag(const std::string& tag) {
  std::vector<std::string> paths;
  int64_t removed_count = 0;
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    std::vector<std::string> keys;
    for (const auto& kv : entries_) {
      if (kv.second.tag == tag) keys.push_back(kv.first);
    }
    paths.reserve(keys.size());
    for (const auto& k : keys) {
      auto it = entries_.find(k);
      if (it != entries_.end()) {
        paths.push_back(it->second.file_path);
        total_cached_bytes_ =
            std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
        entries_.erase(it);
      }
    }
    removed_count = static_cast<int64_t>(keys.size());
    if (removed_count > 0) ScheduleIndexFlush();
  }
  std::error_code ec;
  for (const auto& path : paths) {
    fs::remove(fs::path(Utf8ToWide(path)), ec);
  }
  return removed_count;
}

int64_t CacheStorageIndex::RemoveExpired() {
  CleanupExpiredPartialFiles();
  std::lock_guard<std::mutex> lock(index_mutex_);
  const int64_t removed = static_cast<int64_t>(RemoveExpiredLocked());
  if (removed > 0) ScheduleIndexFlush();
  return removed;
}

int64_t CacheStorageIndex::TrimToSize(int64_t max_bytes) {
  const CacheConfig cfg = GetConfig();
  std::lock_guard<std::mutex> lock(index_mutex_);
  const int64_t evicted = static_cast<int64_t>(
      EnforceQuotaLocked(max_bytes, cfg.max_entries, cfg.eviction_policy, ""));
  if (evicted > 0) ScheduleIndexFlush();
  return evicted;
}

int64_t CacheStorageIndex::ClearAll(bool include_pinned) {
  std::vector<std::string> paths;
  int64_t cleared = 0;
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    std::vector<std::string> keys;
    for (const auto& kv : entries_) {
      if (include_pinned || !kv.second.pinned) keys.push_back(kv.first);
    }
    paths.reserve(keys.size());
    for (const auto& k : keys) {
      auto it = entries_.find(k);
      if (it != entries_.end()) {
        paths.push_back(it->second.file_path);
        total_cached_bytes_ =
            std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
        entries_.erase(it);
      }
    }
    cleared = static_cast<int64_t>(keys.size());
    ScheduleIndexFlush();
  }
  std::error_code ec;
  for (const auto& path : paths) {
    fs::remove(fs::path(Utf8ToWide(path)), ec);
  }
  return cleared;
}

std::vector<CacheRecord> CacheStorageIndex::ListEntries(
    const std::optional<std::string>& tag,
    bool include_expired) {
  const int64_t now = CurrentTimeMs();
  std::vector<CacheRecord> filtered;
  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    for (const auto& kv : entries_) {
      if ((!tag.has_value() || kv.second.tag == *tag) &&
          (include_expired || !kv.second.IsExpired(now))) {
        filtered.push_back(kv.second);
      }
    }
  }
  std::sort(filtered.begin(), filtered.end(),
            [](const CacheRecord& a, const CacheRecord& b) {
              return a.last_accessed_at_ms > b.last_accessed_at_ms;
            });
  return filtered;
}

WireCacheStats CacheStorageIndex::GetStats() {
  const CacheConfig cfg = GetConfig();
  const std::string cache_dir = GetCacheRootDir(true);
  const int64_t now = CurrentTimeMs();

  int64_t total_entries = 0;
  int64_t total_bytes = 0;
  int64_t expired_count = 0;
  int64_t pinned_count = 0;
  int64_t hits = 0;
  int64_t misses = 0;
  int64_t evictions = 0;
  ::flutter::EncodableMap bytes_by_tag;

  {
    std::lock_guard<std::mutex> lock(index_mutex_);
    std::map<std::string, int64_t> tag_sums;
    for (const auto& kv : entries_) {
      total_bytes += kv.second.size_bytes;
      if (kv.second.IsExpired(now)) expired_count++;
      if (kv.second.pinned) pinned_count++;
      const std::string t =
          kv.second.tag.empty() ? "untagged" : kv.second.tag;
      tag_sums[t] += kv.second.size_bytes;
    }
    total_cached_bytes_ = total_bytes;
    total_entries = static_cast<int64_t>(entries_.size());
    hits = hit_count_;
    misses = miss_count_;
    evictions = eviction_count_;
    for (const auto& tkv : tag_sums) {
      bytes_by_tag[::flutter::EncodableValue(tkv.first)] =
          ::flutter::EncodableValue(tkv.second);
    }
  }

  return WireCacheStats(total_entries, total_bytes, expired_count, pinned_count,
                        cfg.max_disk_cache_bytes, cache_dir, hits, misses,
                        evictions, bytes_by_tag);
}

int CacheStorageIndex::RemoveExpiredLocked(const std::string& protected_key) {
  const int64_t now = CurrentTimeMs();
  std::vector<std::string> expired_keys;
  for (const auto& kv : entries_) {
    if (!kv.second.pinned && kv.first != protected_key &&
        kv.second.IsExpired(now)) {
      expired_keys.push_back(kv.first);
    }
  }
  std::error_code ec;
  for (const auto& k : expired_keys) {
    auto it = entries_.find(k);
    if (it != entries_.end()) {
      fs::remove(fs::path(Utf8ToWide(it->second.file_path)), ec);
      total_cached_bytes_ =
          std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
      entries_.erase(it);
    }
  }
  eviction_count_ += static_cast<int64_t>(expired_keys.size());
  return static_cast<int>(expired_keys.size());
}

int CacheStorageIndex::EnforceQuotaLocked(int64_t target_max_bytes,
                                          int max_entries,
                                          const std::string& eviction_policy,
                                          const std::string& protected_key) {
  int evicted = RemoveExpiredLocked(protected_key);
  if (eviction_policy == "ttlOnly") return evicted;
  if (total_cached_bytes_ <= target_max_bytes &&
      static_cast<int>(entries_.size()) <= max_entries) {
    return evicted;
  }

  std::vector<CacheRecord> candidates;
  candidates.reserve(entries_.size());
  for (const auto& kv : entries_) {
    if (!kv.second.pinned && kv.first != protected_key) {
      candidates.push_back(kv.second);
    }
  }
  std::sort(candidates.begin(), candidates.end(),
            [&eviction_policy](const CacheRecord& a, const CacheRecord& b) {
              if (eviction_policy == "lfu") {
                if (a.hit_count != b.hit_count) return a.hit_count < b.hit_count;
                return a.last_accessed_at_ms < b.last_accessed_at_ms;
              }
              if (eviction_policy == "fifo") {
                return a.created_at_ms < b.created_at_ms;
              }
              return a.last_accessed_at_ms < b.last_accessed_at_ms;
            });

  std::error_code ec;
  for (const auto& cand : candidates) {
    if (total_cached_bytes_ <= target_max_bytes &&
        static_cast<int>(entries_.size()) <= max_entries) {
      break;
    }
    auto it = entries_.find(cand.key);
    if (it != entries_.end()) {
      fs::remove(fs::path(Utf8ToWide(it->second.file_path)), ec);
      total_cached_bytes_ =
          std::max<int64_t>(0, total_cached_bytes_ - it->second.size_bytes);
      entries_.erase(it);
      evicted++;
      eviction_count_++;
    }
  }
  return evicted;
}

}  // namespace xue_hua_navite_cache_manager
