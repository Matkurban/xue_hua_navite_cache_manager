#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "chunked_download_engine.h"
#include "cache_utils.h"

#include <windows.h>
#include <objbase.h>
#include <winhttp.h>

#include <algorithm>
#include <atomic>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <functional>
#include <queue>
#include <thread>
#include <utility>

namespace fs = std::filesystem;

namespace xue_hua_navite_cache_manager {

namespace {

std::wstring QueryWinHttpHeader(HINTERNET hRequest, DWORD info_level) {
  DWORD dwSize = 0;
  WinHttpQueryHeaders(hRequest, info_level, WINHTTP_HEADER_NAME_BY_INDEX,
                      nullptr, &dwSize, WINHTTP_NO_HEADER_INDEX);
  if (GetLastError() == ERROR_INSUFFICIENT_BUFFER && dwSize > 0) {
    std::wstring buffer(dwSize / sizeof(wchar_t), L'\0');
    if (WinHttpQueryHeaders(hRequest, info_level, WINHTTP_HEADER_NAME_BY_INDEX,
                            &buffer[0], &dwSize, WINHTTP_NO_HEADER_INDEX)) {
      while (!buffer.empty() && buffer.back() == L'\0') buffer.pop_back();
      return buffer;
    }
  }
  return L"";
}

std::string QueryCustomWinHttpHeader(HINTERNET hRequest,
                                     const wchar_t* header_name) {
  DWORD dwSize = 0;
  WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_CUSTOM, header_name, nullptr,
                      &dwSize, WINHTTP_NO_HEADER_INDEX);
  if (GetLastError() == ERROR_INSUFFICIENT_BUFFER && dwSize > 0) {
    std::wstring buffer(dwSize / sizeof(wchar_t), L'\0');
    if (WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_CUSTOM, header_name,
                            &buffer[0], &dwSize, WINHTTP_NO_HEADER_INDEX)) {
      while (!buffer.empty() && buffer.back() == L'\0') buffer.pop_back();
      return WideToUtf8(buffer);
    }
  }
  return "";
}

bool IsIdentityContentEncoding(HINTERNET hRequest) {
  const std::string enc = AsciiLower(
      TrimAscii(QueryCustomWinHttpHeader(hRequest, L"Content-Encoding")));
  return enc.empty() || enc == "identity";
}

int64_t QueryContentLength(HINTERNET hRequest) {
  const std::string raw = TrimAscii(
      WideToUtf8(QueryWinHttpHeader(hRequest, WINHTTP_QUERY_CONTENT_LENGTH)));
  if (raw.empty()) return -1;
  char* end_ptr = nullptr;
  const long long parsed = std::strtoll(raw.c_str(), &end_ptr, 10);
  if (end_ptr == raw.c_str() || parsed < 0) return -1;
  return static_cast<int64_t>(parsed);
}

bool WriteAllAtOffset(HANDLE file_handle,
                      int64_t offset,
                      const uint8_t* data,
                      DWORD length) {
  LARGE_INTEGER li;
  li.QuadPart = offset;
  if (!SetFilePointerEx(file_handle, li, nullptr, FILE_BEGIN)) {
    return false;
  }
  DWORD total_written = 0;
  while (total_written < length) {
    DWORD written = 0;
    if (!WriteFile(file_handle, data + total_written, length - total_written,
                   &written, nullptr) ||
        written == 0) {
      return false;
    }
    total_written += written;
  }
  return true;
}

/// 连接许可池 RAII 守卫，确保任意早退或异常路径均归还许可。
///
/// RAII guard for `ConnectionPermitLimiter` ensuring permits are never leaked.
struct ScopedConnectionPermit {
  ConnectionPermitLimiter* limiter = nullptr;
  bool held = false;

  ScopedConnectionPermit() = default;
  explicit ScopedConnectionPermit(ConnectionPermitLimiter* l, bool acquired)
      : limiter(l), held(acquired) {}
  ScopedConnectionPermit(const ScopedConnectionPermit&) = delete;
  ScopedConnectionPermit& operator=(const ScopedConnectionPermit&) = delete;

  void ReleaseNow() {
    if (held && limiter != nullptr) {
      held = false;
      limiter->Release();
    }
  }

  ~ScopedConnectionPermit() { ReleaseNow(); }
};

/// 线程组 RAII 汇合守卫，确保异常路径下所有已启动工作线程都能安全 `join()`。
///
/// RAII guard joining all spawned worker threads on scope exit.
struct WorkerJoinGuard {
  std::vector<std::thread>& threads;
  explicit WorkerJoinGuard(std::vector<std::thread>& t) : threads(t) {}
  ~WorkerJoinGuard() {
    for (auto& t : threads) {
      if (t.joinable()) t.join();
    }
  }
};

/// 托管单个 WinHTTP 会话与请求句柄，并绑定至 `DownloadControl` 实现无竞态暂停/取消中断。
///
/// RAII wrapper around a WinHTTP request lifecycle bound to `DownloadControl` for safe abort.
struct WinHttpRequestHandle {
  HINTERNET session = nullptr;
  HINTERNET connect = nullptr;
  HINTERNET request = nullptr;
  std::shared_ptr<ActiveWinHttpHandle> active_guard;
  std::shared_ptr<DownloadControl> bound_control;

  void Close() {
    if (bound_control && active_guard) {
      bound_control->UnregisterHandle(active_guard);
    }
    if (active_guard) {
      active_guard->CloseOnce();
      active_guard.reset();
      request = nullptr;
    } else if (request) {
      WinHttpCloseHandle(request);
      request = nullptr;
    }
    bound_control.reset();
    if (connect) {
      WinHttpCloseHandle(connect);
      connect = nullptr;
    }
    if (session) {
      WinHttpCloseHandle(session);
      session = nullptr;
    }
  }

  ~WinHttpRequestHandle() { Close(); }
};

bool OpenWinHttpGet(
    const std::string& url,
    int connect_timeout_ms,
    int read_timeout_ms,
    const std::map<std::string, std::string>& default_headers,
    const std::map<std::string, std::string>& request_headers,
    const std::map<std::string, std::string>& extra_headers,
    const std::shared_ptr<DownloadControl>& control,
    WinHttpRequestHandle* out_handle,
    DWORD* out_status_code,
    std::string* out_error) {
  if (control && control->IsStopped()) {
    *out_error = "Stopped";
    return false;
  }
  const std::wstring wurl = Utf8ToWide(url);
  URL_COMPONENTS urlComp = {};
  urlComp.dwStructSize = sizeof(urlComp);
  const size_t buf_len = std::max<size_t>(2048, wurl.size() + 1);
  std::vector<wchar_t> hostName(buf_len, L'\0');
  std::vector<wchar_t> urlPath(buf_len, L'\0');
  urlComp.lpszHostName = hostName.data();
  urlComp.dwHostNameLength = static_cast<DWORD>(hostName.size());
  urlComp.lpszUrlPath = urlPath.data();
  urlComp.dwUrlPathLength = static_cast<DWORD>(urlPath.size());

  if (!WinHttpCrackUrl(wurl.c_str(), static_cast<DWORD>(wurl.size()), 0,
                       &urlComp)) {
    *out_error = "WinHttpCrackUrl failed";
    return false;
  }

  out_handle->session = WinHttpOpen(
      L"XueHuaNativeCacheManager/1.4", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
      WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if (!out_handle->session) {
    *out_error = "WinHttpOpen failed";
    return false;
  }
  WinHttpSetTimeouts(out_handle->session, connect_timeout_ms,
                     connect_timeout_ms, read_timeout_ms, read_timeout_ms);

  out_handle->connect =
      WinHttpConnect(out_handle->session, hostName.data(), urlComp.nPort, 0);
  if (!out_handle->connect) {
    out_handle->Close();
    *out_error = "WinHttpConnect failed";
    return false;
  }

  const DWORD flags =
      (urlComp.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0;
  out_handle->request = WinHttpOpenRequest(
      out_handle->connect, L"GET", urlPath.data(), nullptr, WINHTTP_NO_REFERER,
      WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
  if (!out_handle->request) {
    out_handle->Close();
    *out_error = "WinHttpOpenRequest failed";
    return false;
  }

  std::map<std::string, std::pair<std::string, std::string>> merged;
  for (const auto& kv : default_headers) {
    const std::string clean = SanitizeHeaderName(kv.first);
    if (!clean.empty()) {
      merged[AsciiLower(clean)] =
          std::make_pair(clean, SanitizeHeaderValue(kv.second));
    }
  }
  for (const auto& kv : request_headers) {
    const std::string clean = SanitizeHeaderName(kv.first);
    if (!clean.empty()) {
      merged[AsciiLower(clean)] =
          std::make_pair(clean, SanitizeHeaderValue(kv.second));
    }
  }
  for (const auto& kv : extra_headers) {
    const std::string clean = SanitizeHeaderName(kv.first);
    const std::string lower = AsciiLower(clean);
    if (!clean.empty() &&
        (merged.find(lower) == merged.end() || lower == "range" ||
         lower == "if-range" || lower == "accept-encoding")) {
      merged[lower] = std::make_pair(clean, SanitizeHeaderValue(kv.second));
    }
  }
  for (const auto& kv : merged) {
    const std::wstring hdr =
        Utf8ToWide(kv.second.first + ": " + kv.second.second);
    WinHttpAddRequestHeaders(out_handle->request, hdr.c_str(),
                             static_cast<DWORD>(hdr.size()),
                             WINHTTP_ADDREQ_FLAG_ADD |
                                 WINHTTP_ADDREQ_FLAG_REPLACE);
  }

  // 注册到 DownloadControl，保证暂停/取消能立即打断阻塞中的 WinHttpReceiveResponse / ReadData
  out_handle->active_guard = std::make_shared<ActiveWinHttpHandle>();
  out_handle->active_guard->request_handle = out_handle->request;
  out_handle->bound_control = control;
  if (control) {
    control->RegisterHandle(out_handle->active_guard);
    if (control->IsStopped()) {
      out_handle->Close();
      *out_error = "Stopped";
      return false;
    }
  }

  BOOL ok = WinHttpSendRequest(out_handle->request,
                               WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                               WINHTTP_NO_REQUEST_DATA, 0, 0, 0);
  if (ok) ok = WinHttpReceiveResponse(out_handle->request, nullptr);
  if (!ok) {
    out_handle->Close();
    *out_error = (control && control->IsStopped())
                     ? "Stopped"
                     : "WinHttpSendRequest/ReceiveResponse failed";
    return false;
  }

  DWORD status = 0;
  DWORD sz = sizeof(status);
  if (!WinHttpQueryHeaders(
          out_handle->request,
          WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
          WINHTTP_HEADER_NAME_BY_INDEX, &status, &sz,
          WINHTTP_NO_HEADER_INDEX)) {
    out_handle->Close();
    *out_error = "WinHttpQueryHeaders status failed";
    return false;
  }
  *out_status_code = status;
  return true;
}

}  // namespace

ChunkedDownloadEngine::ChunkedDownloadEngine(CacheStorageIndex* storage,
                                             ProgressCallback emit_progress)
    : storage_(storage), emit_progress_(std::move(emit_progress)) {
  EnsureDownloadWorkers(max_concurrent_downloads_);
}

ChunkedDownloadEngine::~ChunkedDownloadEngine() {
  {
    std::lock_guard<std::mutex> lock(flight_mutex_);
    for (auto& kv : active_controls_) {
      if (kv.second) {
        kv.second->canceled.store(true);
        kv.second->AbortAllHandles();
      }
    }
  }
  conn_limiter_.NotifyAll();

  {
    std::lock_guard<std::mutex> lock(pool_mutex_);
    pool_stopping_ = true;
  }
  pool_cv_.notify_all();
  for (auto& worker : download_workers_) {
    if (worker.joinable()) worker.join();
  }
}

bool ChunkedDownloadEngine::IsKeyActive(const std::string& key) const {
  std::lock_guard<std::mutex> lock(flight_mutex_);
  return in_flight_.find(key) != in_flight_.end() ||
         active_controls_.find(key) != active_controls_.end();
}

void ChunkedDownloadEngine::UpdateConcurrencyLimits(
    int max_concurrent_downloads,
    int max_total_connections) {
  conn_limiter_.UpdateLimit(max_total_connections);
  EnsureDownloadWorkers(max_concurrent_downloads);
}

void ChunkedDownloadEngine::EnsureDownloadWorkers(int workers) {
  if (workers < 1) workers = 1;
  std::lock_guard<std::mutex> lock(pool_mutex_);
  max_concurrent_downloads_ = workers;
  while (static_cast<int>(download_workers_.size()) < workers) {
    download_workers_.emplace_back([this]() { DownloadWorkerLoop(); });
  }
  pool_cv_.notify_all();
}

void ChunkedDownloadEngine::DownloadWorkerLoop() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool com_ready = SUCCEEDED(com_hr);
  for (;;) {
    std::function<void()> job;
    {
      std::unique_lock<std::mutex> lock(pool_mutex_);
      pool_cv_.wait(lock, [this]() {
        return pool_stopping_ ||
               (!download_jobs_.empty() &&
                active_download_slots_ < std::max(1, max_concurrent_downloads_));
      });
      if (pool_stopping_ || download_jobs_.empty()) break;
      job = std::move(download_jobs_.front());
      download_jobs_.pop();
      active_download_slots_ += 1;
    }
    try {
      job();
    } catch (...) {
    }
    {
      std::lock_guard<std::mutex> lock(pool_mutex_);
      active_download_slots_ -= 1;
    }
    pool_cv_.notify_all();
  }
  if (com_ready) CoUninitialize();
}

void ChunkedDownloadEngine::PostDownloadJob(std::function<void()> job) {
  if (!job) return;
  {
    std::lock_guard<std::mutex> lock(pool_mutex_);
    if (pool_stopping_) return;
    download_jobs_.push(std::move(job));
  }
  pool_cv_.notify_one();
}

bool ChunkedDownloadEngine::CancelDownload(
    const std::string& key_or_url,
    bool delete_partial,
    const std::function<void(std::function<void()>)>& post_io) {
  const std::string sha_key = ComputeBCryptHash(
      reinterpret_cast<const uint8_t*>(key_or_url.data()), key_or_url.size(),
      "sha256");

  std::shared_ptr<DownloadControl> matched;
  {
    std::lock_guard<std::mutex> lock(flight_mutex_);
    auto ctrl_it = active_controls_.find(key_or_url);
    if (ctrl_it == active_controls_.end()) {
      ctrl_it = active_controls_.find(sha_key);
    }
    if (ctrl_it != active_controls_.end()) {
      matched = ctrl_it->second;
    }
  }
  if (matched) {
    matched->delete_partial_on_cancel.store(delete_partial);
    matched->canceled.store(true);
    matched->AbortAllHandles();
    conn_limiter_.NotifyAll();
    return true;
  }
  if (delete_partial && post_io) {
    post_io([this, key_or_url, sha_key]() {
      storage_->DeletePartialFiles(key_or_url);
      storage_->DeletePartialFiles(sha_key);
    });
  }
  return false;
}

bool ChunkedDownloadEngine::PauseDownload(const std::string& key_or_url) {
  const std::string sha_key = ComputeBCryptHash(
      reinterpret_cast<const uint8_t*>(key_or_url.data()), key_or_url.size(),
      "sha256");

  std::shared_ptr<DownloadControl> matched;
  {
    std::lock_guard<std::mutex> lock(flight_mutex_);
    auto ctrl_it = active_controls_.find(key_or_url);
    if (ctrl_it == active_controls_.end()) {
      ctrl_it = active_controls_.find(sha_key);
    }
    if (ctrl_it != active_controls_.end()) {
      matched = ctrl_it->second;
    }
  }
  if (matched) {
    matched->paused.store(true);
    matched->AbortAllHandles();
    conn_limiter_.NotifyAll();
    return true;
  }
  return false;
}

void ChunkedDownloadEngine::FinishInFlight(
    const std::string& key,
    const std::shared_ptr<InFlightDownload>& state,
    const DownloadOutcome& outcome) {
  std::vector<std::function<void(const DownloadOutcome&)>> waiters;
  std::vector<PendingRequest> pending;
  {
    std::lock_guard<std::mutex> lock(flight_mutex_);
    auto it = in_flight_.find(key);
    if (it != in_flight_.end() && it->second == state) {
      waiters.swap(it->second->waiters);
      pending.swap(it->second->pending_after_stop);
      in_flight_.erase(it);
    } else if (state) {
      waiters.swap(state->waiters);
      pending.swap(state->pending_after_stop);
    }
    auto ctrl = active_controls_.find(key);
    if (ctrl != active_controls_.end() && state &&
        ctrl->second == state->control) {
      active_controls_.erase(ctrl);
    }
  }
  for (const auto& waiter : waiters) waiter(outcome);

  bool stopping = false;
  {
    std::lock_guard<std::mutex> lock(pool_mutex_);
    stopping = pool_stopping_;
  }
  if (stopping) {
    DownloadOutcome canceled;
    canceled.error_code = "CANCELED";
    canceled.error_msg = "Download engine shutting down";
    for (const auto& p : pending) p.callback(canceled);
  } else {
    for (const auto& p : pending) {
      ScheduleDownload(p.request, p.callback);
    }
  }
}

void ChunkedDownloadEngine::ScheduleDownload(
    const WireCacheRequest& request,
    const std::function<void(const DownloadOutcome&)>& callback) {
  const int64_t start_ms = CurrentTimeMs();
  const std::string url = TrimAscii(request.url());
  if (url.empty()) {
    DownloadOutcome outcome;
    outcome.error_code = "INVALID_URL";
    outcome.error_msg = "URL is required";
    callback(outcome);
    return;
  }

  const std::string custom_key =
      request.custom_key() ? *request.custom_key() : "";
  const std::string tag = request.tag() ? *request.tag() : "";
  const bool force_refresh = request.force_refresh();
  const bool pinned = request.pinned();
  const std::string key = storage_->ResolveKey(url, custom_key);

  if (!force_refresh) {
    WireCacheFetchResult cached(WireCacheResultSource::kCacheHit, 0, false,
                                false, 1, 1);
    if (storage_->TryServeFreshCache(key, tag, pinned, start_ms, &cached)) {
      const auto* entry_copy = cached.entry();
      if (entry_copy != nullptr && emit_progress_) {
        emit_progress_(key, url, WireCacheTransferState::kCacheHit,
                       entry_copy->size_bytes(), entry_copy->size_bytes(),
                       entry_copy->file_path(), "", 0, 0, 1, 1, false, false);
      }
      DownloadOutcome early;
      early.ok = true;
      early.result = std::move(cached);
      callback(early);
      return;
    }
  }

  std::shared_ptr<InFlightDownload> state;
  {
    std::lock_guard<std::mutex> lock(flight_mutex_);
    auto existing = in_flight_.find(key);
    if (existing != in_flight_.end()) {
      if (existing->second->control && existing->second->control->IsStopped()) {
        existing->second->pending_after_stop.push_back({request, callback});
      } else {
        existing->second->waiters.push_back(callback);
      }
      return;
    }
    state = std::make_shared<InFlightDownload>();
    state->control = std::make_shared<DownloadControl>();
    state->waiters.push_back(callback);
    in_flight_[key] = state;
    active_controls_[key] = state->control;
  }

  PostDownloadJob([this, request, key, state]() {
    DownloadOutcome outcome;
    try {
      outcome = ExecuteDownload(request, state->control);
    } catch (const std::exception& ex) {
      outcome.error_code = "DOWNLOAD_FAILED";
      outcome.error_msg = ex.what();
    } catch (...) {
      outcome.error_code = "DOWNLOAD_FAILED";
      outcome.error_msg = "Download failed";
    }
    FinishInFlight(key, state, outcome);
  });
}

DownloadOutcome ChunkedDownloadEngine::ExecuteDownload(
    const WireCacheRequest& request,
    const std::shared_ptr<DownloadControl>& control) {
  DownloadOutcome outcome;
  const int64_t start_ms = CurrentTimeMs();
  const std::string url = TrimAscii(request.url());
  if (url.empty()) {
    outcome.error_code = "INVALID_URL";
    outcome.error_msg = "URL is required";
    return outcome;
  }

  const std::string custom_key =
      request.custom_key() ? *request.custom_key() : "";
  const std::string tag = request.tag() ? *request.tag() : "";
  const std::string file_extension =
      request.file_extension() ? *request.file_extension() : "";
  const bool has_ttl = request.ttl_seconds() != nullptr;
  const int64_t ttl_override = has_ttl ? *request.ttl_seconds() : 0;
  const bool force_refresh = request.force_refresh();
  const bool fallback_on_error = request.fallback_to_cache_on_error();
  const bool pinned = request.pinned();
  const WireCacheChecksumAlgorithm checksum_alg = request.checksum_algorithm();
  const std::string checksum_alg_str = ChecksumAlgToString(checksum_alg);
  const std::string expected_checksum = AsciiLower(
      TrimAscii(request.expected_checksum() ? *request.expected_checksum() : ""));
  const auto req_headers = ExtractStringMap(request.headers());

  const CacheConfig cfg = storage_->GetConfig();
  const bool eff_chunked = request.enable_chunked_download()
                               ? *request.enable_chunked_download()
                               : cfg.enable_chunked_download;
  const bool eff_resumable = request.enable_resumable_download()
                                 ? *request.enable_resumable_download()
                                 : cfg.enable_resumable_download;
  const int raw_threads = request.chunk_download_threads()
                              ? static_cast<int>(*request.chunk_download_threads())
                              : cfg.chunk_download_threads;
  const int eff_threads = std::max(
      1, std::min(raw_threads, std::max(1, cfg.max_total_download_connections)));
  const int64_t eff_chunk_size = std::max<int64_t>(
      64LL * 1024LL,
      request.chunk_size_bytes() ? *request.chunk_size_bytes()
                                 : cfg.chunk_size_bytes);

  const std::string key = storage_->ResolveKey(url, custom_key);
  const std::string file_stem = SafeFileStem(key);
  CacheRecord existing_record;
  WireCacheFetchResult fresh_hit(WireCacheResultSource::kCacheHit, 0, false,
                                 false, 1, 1);
  if (storage_->LookupExistingOrRecordMiss(key, force_refresh, tag, pinned,
                                           start_ms, &fresh_hit,
                                           &existing_record)) {
    const auto* entry_copy = fresh_hit.entry();
    if (entry_copy != nullptr && emit_progress_) {
      emit_progress_(key, url, WireCacheTransferState::kCacheHit,
                     entry_copy->size_bytes(), entry_copy->size_bytes(),
                     entry_copy->file_path(), "", 0, 0, 1, 1, false, false);
    }
    outcome.ok = true;
    outcome.result = std::move(fresh_hit);
    return outcome;
  }
  const bool has_existing = !existing_record.key.empty();

  if (emit_progress_) {
    emit_progress_(key, url, WireCacheTransferState::kStarted, 0, -1, "", "", 0,
                   0, 0, 0, false, false);
  }

  auto make_stopped_outcome = [&]() -> DownloadOutcome {
    DownloadOutcome out;
    const bool is_canceled = control && control->canceled.load();
    out.error_code = is_canceled ? "CANCELED" : "PAUSED";
    out.error_msg = is_canceled ? "Download canceled" : "Download paused";
    return out;
  };

  auto commit_file = [&](const fs::path& src_file, DWORD http_status,
                         const std::string& content_type,
                         const std::string& etag,
                         const std::string& last_modified,
                         const std::string& cache_control, bool used_chunked,
                         bool resumed_from_partial, int chunk_count,
                         int threads_used) -> DownloadOutcome {
    DownloadOutcome out;
    std::string computed_hash;
    if (checksum_alg != WireCacheChecksumAlgorithm::kNone) {
      computed_hash = ComputeBCryptFileHash(src_file, checksum_alg_str);
      if (!expected_checksum.empty() &&
          AsciiLower(computed_hash) != expected_checksum) {
        std::error_code ec;
        fs::remove(src_file, ec);
        storage_->DeletePartialFiles(key);
        if (emit_progress_) {
          emit_progress_(key, url, WireCacheTransferState::kFailed, 0, -1, "",
                         "Checksum mismatch", 0, 0, 0, 0, false, false);
        }
        out.error_code = "CHECKSUM_MISMATCH";
        out.error_msg = "Checksum mismatch";
        return out;
      }
    }

    const std::string ext = InferExtension(url, content_type, file_extension);
    const fs::path dest_path =
        fs::path(Utf8ToWide(storage_->GetCacheRootDir(true))) /
        Utf8ToWide(file_stem + "." + ext);
    if (!MoveFileExW(src_file.wstring().c_str(), dest_path.wstring().c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
      std::error_code ec;
      fs::remove(src_file, ec);
      if (emit_progress_) {
        emit_progress_(key, url, WireCacheTransferState::kFailed, 0, -1, "",
                       "Failed committing cached file", 0, 0, 0, 0, false,
                       false);
      }
      out.error_code = "DISK_WRITE_ERROR";
      out.error_msg = "Failed committing cached file";
      return out;
    }

    std::error_code ec;
    const int64_t final_size =
        static_cast<int64_t>(fs::file_size(dest_path, ec));
    const int64_t now = CurrentTimeMs();
    const auto header_ttl = cfg.respect_http_cache_headers
                                ? ParseMaxAgeSeconds(cache_control)
                                : std::nullopt;
    const int64_t ttl_sec =
        has_ttl ? ttl_override
                : (header_ttl ? *header_ttl : cfg.default_ttl_seconds);

    CacheRecord record;
    record.key = key;
    record.url = url;
    record.file_path = WideToUtf8(dest_path.wstring());
    record.size_bytes = final_size;
    record.created_at_ms = now;
    record.last_accessed_at_ms = now;
    record.expires_at_ms = now + ttl_sec * 1000LL;
    record.hit_count = 1;
    record.tag = tag;
    record.mime_type =
        content_type.empty() ? "application/octet-stream" : content_type;
    record.etag = etag;
    record.last_modified = last_modified;
    record.checksum = computed_hash;
    record.checksum_algorithm = checksum_alg_str;
    record.pinned = pinned;

    WireCacheEntry wire_entry = storage_->PutRecord(record, cfg.auto_trim_on_write);

    if (emit_progress_) {
      emit_progress_(key, url, WireCacheTransferState::kCompleted, final_size,
                     final_size, record.file_path, "", 0, 0, chunk_count,
                     chunk_count, used_chunked, resumed_from_partial);
    }
    const int64_t status_val = static_cast<int64_t>(http_status);
    out.ok = true;
    out.result = WireCacheFetchResult(
        &wire_entry, WireCacheResultSource::kNetworkDownload, &status_val,
        CurrentTimeMs() - start_ms, used_chunked, resumed_from_partial,
        chunk_count, threads_used);
    return out;
  };

  auto try_handle_304 = [&](HINTERNET hReq) -> std::optional<DownloadOutcome> {
    const std::string new_etag =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_ETAG));
    const std::string new_last_mod =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_LAST_MODIFIED));
    const std::string cache_control =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_CACHE_CONTROL));
    const int64_t now = CurrentTimeMs();
    const auto header_ttl = cfg.respect_http_cache_headers
                                ? ParseMaxAgeSeconds(cache_control)
                                : std::nullopt;
    const int64_t ttl_sec =
        has_ttl ? ttl_override
                : (header_ttl ? *header_ttl : cfg.default_ttl_seconds);

    auto wire_opt = storage_->UpdateAfter304(key, existing_record, now, ttl_sec,
                                             new_etag, new_last_mod, tag,
                                             pinned);
    if (!wire_opt.has_value()) {
      return std::nullopt;
    }
    if (emit_progress_) {
      emit_progress_(key, url, WireCacheTransferState::kCacheHit,
                     wire_opt->size_bytes(), wire_opt->size_bytes(),
                     wire_opt->file_path(), "", 0, 0, 1, 1, false, false);
    }
    const int64_t status_val = 304;
    DownloadOutcome out;
    out.ok = true;
    out.result = WireCacheFetchResult(
        &(*wire_opt), WireCacheResultSource::kRevalidated, &status_val,
        now - start_ms, false, false, 1, 1);
    return out;
  };

  auto stream_single_handle = [&](HINTERNET hReq, DWORD status,
                                  int64_t expected_override) -> DownloadOutcome {
    const std::string content_type =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_CONTENT_TYPE));
    const std::string etag =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_ETAG));
    const std::string last_modified =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_LAST_MODIFIED));
    const std::string cache_control =
        WideToUtf8(QueryWinHttpHeader(hReq, WINHTTP_QUERY_CACHE_CONTROL));
    const int64_t expected_total =
        expected_override >= 0 ? expected_override : QueryContentLength(hReq);

    const fs::path tmp_path =
        fs::path(Utf8ToWide(storage_->GetCacheRootDir(true))) /
        Utf8ToWide(file_stem + "." + UniqueTempSuffix() + ".tmp");
    HANDLE hFile = CreateFileW(tmp_path.wstring().c_str(), GENERIC_WRITE, 0,
                               nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                               nullptr);
    if (hFile == INVALID_HANDLE_VALUE) {
      DownloadOutcome out;
      out.error_code = "DISK_WRITE_ERROR";
      out.error_msg = "Failed creating temporary file";
      return out;
    }

    std::vector<uint8_t> buf(kStreamBufferBytes);
    int64_t received = 0;
    int64_t last_emit_ms = 0;
    SpeedTracker speed_tracker(0);
    bool read_failed = false;
    bool disk_write_failed = false;

    for (;;) {
      if (control && control->IsStopped()) break;
      DWORD avail = 0;
      if (!WinHttpQueryDataAvailable(hReq, &avail)) {
        read_failed = true;
        break;
      }
      if (avail == 0) break;
      const DWORD to_read =
          std::min<DWORD>(avail, static_cast<DWORD>(buf.size()));
      DWORD got = 0;
      if (!WinHttpReadData(hReq, buf.data(), to_read, &got)) {
        read_failed = true;
        break;
      }
      if (got == 0) break;
      DWORD written = 0;
      if (!WriteFile(hFile, buf.data(), got, &written, nullptr) ||
          written != got) {
        disk_write_failed = true;
        break;
      }
      received += got;
      const int64_t now_ms = CurrentTimeMs();
      if (last_emit_ms == 0 || now_ms - last_emit_ms >= 50 ||
          (expected_total > 0 && received >= expected_total)) {
        last_emit_ms = now_ms;
        if (emit_progress_) {
          emit_progress_(key, url, WireCacheTransferState::kInProgress, received,
                         expected_total, "", "", speed_tracker.Sample(received),
                         1, 0, 1, false, false);
        }
      }
    }
    CloseHandle(hFile);

    if (control && control->IsStopped()) {
      std::error_code ec;
      fs::remove(tmp_path, ec);
      return make_stopped_outcome();
    }
    if (disk_write_failed) {
      std::error_code ec;
      fs::remove(tmp_path, ec);
      DownloadOutcome out;
      out.error_code = "DISK_WRITE_ERROR";
      out.error_msg = "Failed writing response body to disk";
      return out;
    }
    if (read_failed) {
      std::error_code ec;
      fs::remove(tmp_path, ec);
      DownloadOutcome out;
      out.error_code = "NETWORK_ERROR";
      out.error_msg = "Failed reading response body";
      return out;
    }
    if (expected_total >= 0 && received != expected_total) {
      std::error_code ec;
      fs::remove(tmp_path, ec);
      DownloadOutcome out;
      out.error_code = "NETWORK_ERROR";
      out.error_msg = "Truncated response body";
      return out;
    }
    return commit_file(tmp_path, status, content_type, etag, last_modified,
                       cache_control, false, false, 1, 1);
  };

  std::function<DownloadOutcome(bool)> run_single_get =
      [&](bool allow_conditional) -> DownloadOutcome {
    std::map<std::string, std::string> extra;
    extra["Accept-Encoding"] = "identity";
    if (allow_conditional && cfg.respect_http_cache_headers && has_existing) {
      if (!existing_record.etag.empty()) {
        extra["If-None-Match"] = existing_record.etag;
      }
      if (!existing_record.last_modified.empty()) {
        extra["If-Modified-Since"] = existing_record.last_modified;
      }
    }
    if (!conn_limiter_.Acquire(control)) {
      return make_stopped_outcome();
    }
    ScopedConnectionPermit guard(&conn_limiter_, true);

    WinHttpRequestHandle http;
    DWORD status = 0;
    std::string err;
    if (!OpenWinHttpGet(url, cfg.connect_timeout_ms, cfg.read_timeout_ms,
                        cfg.default_headers, req_headers, extra, control, &http,
                        &status, &err)) {
      if (control && control->IsStopped()) return make_stopped_outcome();
      DownloadOutcome out;
      out.error_code = "NETWORK_ERROR";
      out.error_msg = err;
      return out;
    }
    if (status == 304 && allow_conditional && has_existing) {
      if (auto res304 = try_handle_304(http.request)) {
        return *res304;
      }
      http.Close();
      guard.ReleaseNow();
      return run_single_get(false);
    }
    if (status < 200 || status >= 300) {
      DownloadOutcome out;
      out.error_code = "HTTP_ERROR";
      out.error_msg = "HTTP status " + std::to_string(status);
      return out;
    }
    return stream_single_handle(http.request, status, -1);
  };

  auto run_chunked = [&](PartialDownloadMeta meta, bool is_resumed,
                         WinHttpRequestHandle* probe_http,
                         ScopedConnectionPermit* probe_permit,
                         bool* out_mutated) -> DownloadOutcome {
    *out_mutated = false;
    const std::string partial_path = storage_->GetPartialFilePath(key);
    const std::wstring partial_w = Utf8ToWide(partial_path);
    const int total_chunks = static_cast<int>(meta.chunks.size());

    std::mutex coord_mu;
    std::queue<size_t> pending_indices;
    for (size_t i = 0; i < meta.chunks.size(); ++i) {
      if (probe_http != nullptr && i == 0) continue;
      if (!meta.chunks[i].IsComplete()) pending_indices.push(i);
    }

    std::atomic<int64_t> bytes_received{meta.DownloadedBytes()};
    std::atomic<int> completed_chunks{meta.CompletedChunks()};
    std::atomic<int> active_workers{probe_http != nullptr ? 1 : 0};
    std::atomic<int> peak_workers{1};
    std::atomic<bool> failed{false};
    std::atomic<bool> mutated{false};
    std::string fatal_code = "NETWORK_ERROR";
    std::string fatal_msg = "Chunk download failed";
    int64_t last_emit_ms = 0;
    int64_t last_meta_ms = CurrentTimeMs();
    SpeedTracker speed_tracker(bytes_received.load());

    auto sibling_stopped = [&]() -> bool {
      return failed.load(std::memory_order_acquire) ||
             mutated.load(std::memory_order_acquire);
    };

    auto update_peak = [&](int cur) {
      int prev = peak_workers.load();
      while (cur > prev && !peak_workers.compare_exchange_weak(prev, cur)) {
      }
    };

    auto emit_chunk_progress = [&](bool force) {
      int64_t recv = 0;
      int active = 0;
      int completed = 0;
      {
        std::lock_guard<std::mutex> lk(coord_mu);
        const int64_t now = CurrentTimeMs();
        if (!force && now - last_emit_ms < 50) return;
        last_emit_ms = now;
        recv = std::min<int64_t>(bytes_received.load(), meta.total_bytes);
        active = active_workers.load();
        completed = completed_chunks.load();
      }
      if (emit_progress_) {
        emit_progress_(key, url, WireCacheTransferState::kInProgress, recv,
                       meta.total_bytes, "", "", speed_tracker.Sample(recv),
                       active, completed, total_chunks, total_chunks > 1,
                       is_resumed);
      }
    };

    auto flush_meta = [&](bool force) {
      PartialDownloadMeta snapshot;
      {
        std::lock_guard<std::mutex> lk(coord_mu);
        const int64_t now = CurrentTimeMs();
        if (!force && now - last_meta_ms < 250) return;
        last_meta_ms = now;
        meta.updated_at_ms = now;
        meta.expires_at_ms = now + cfg.incomplete_download_ttl_seconds * 1000LL;
        snapshot = meta;
      }
      storage_->WritePartialMetaAtomic(snapshot);
    };

    auto stream_into_chunk = [&](HINTERNET hReq, size_t chunk_idx) -> bool {
      HANDLE hFile = CreateFileW(partial_w.c_str(), GENERIC_WRITE,
                                 FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                                 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
      if (hFile == INVALID_HANDLE_VALUE) return false;
      std::vector<uint8_t> buf(kStreamBufferBytes);
      int64_t since_meta = 0;
      bool ok = true;
      int64_t chunk_start = 0;
      int64_t chunk_len = 0;
      int64_t cur_downloaded = 0;
      {
        std::lock_guard<std::mutex> lk(coord_mu);
        chunk_start = meta.chunks[chunk_idx].start;
        chunk_len = meta.chunks[chunk_idx].Length();
        cur_downloaded = meta.chunks[chunk_idx].downloaded;
      }
      while (cur_downloaded < chunk_len) {
        if ((control && control->IsStopped()) || sibling_stopped()) {
          break;
        }
        DWORD avail = 0;
        if (!WinHttpQueryDataAvailable(hReq, &avail)) {
          ok = false;
          break;
        }
        if (avail == 0) break;
        const int64_t rem = chunk_len - cur_downloaded;
        const DWORD to_read = static_cast<DWORD>(std::min<int64_t>(
            rem, std::min<int64_t>(avail, static_cast<int64_t>(buf.size()))));
        DWORD got = 0;
        if (!WinHttpReadData(hReq, buf.data(), to_read, &got)) {
          ok = false;
          break;
        }
        if (got == 0) break;
        if (!WriteAllAtOffset(hFile, chunk_start + cur_downloaded, buf.data(),
                              got)) {
          ok = false;
          break;
        }
        cur_downloaded += got;
        {
          std::lock_guard<std::mutex> lk(coord_mu);
          meta.chunks[chunk_idx].downloaded = cur_downloaded;
        }
        bytes_received.fetch_add(got);
        since_meta += got;
        emit_chunk_progress(false);
        if (since_meta >= 512LL * 1024LL) {
          since_meta = 0;
          flush_meta(false);
        }
      }
      CloseHandle(hFile);
      return ok && cur_downloaded >= chunk_len;
    };

    auto download_chunk_with_retry = [&](size_t idx) {
      int attempt = 0;
      for (;;) {
        int64_t range_start = 0;
        int64_t range_end = 0;
        bool already_done = false;
        {
          std::lock_guard<std::mutex> lk(coord_mu);
          already_done = meta.chunks[idx].IsComplete();
          range_start = meta.chunks[idx].start + meta.chunks[idx].downloaded;
          range_end = meta.chunks[idx].end;
        }
        if (already_done) return;
        if ((control && control->IsStopped()) || sibling_stopped()) {
          return;
        }
        if (!conn_limiter_.Acquire(control, sibling_stopped)) return;
        ScopedConnectionPermit chunk_permit(&conn_limiter_, true);

        std::map<std::string, std::string> extra;
        extra["Range"] =
            "bytes=" + std::to_string(range_start) + "-" +
            std::to_string(range_end);
        extra["Accept-Encoding"] = "identity";
        if (IsStrongETag(meta.etag)) {
          extra["If-Range"] = meta.etag;
        } else if (!meta.last_modified.empty()) {
          extra["If-Range"] = meta.last_modified;
        }

        WinHttpRequestHandle http;
        DWORD status = 0;
        std::string err;
        bool opened = OpenWinHttpGet(
            url, cfg.connect_timeout_ms, cfg.read_timeout_ms,
            cfg.default_headers, req_headers, extra, control, &http, &status,
            &err);
        bool chunk_done = false;
        bool local_mutated = false;

        if (opened) {
          if (status == 200 || status == 412 || status == 416) {
            local_mutated = true;
          } else if (status == 206) {
            const auto cr = ParseContentRange(
                QueryCustomWinHttpHeader(http.request, L"Content-Range"));
            const std::string resp_etag =
                WideToUtf8(QueryWinHttpHeader(http.request, WINHTTP_QUERY_ETAG));
            const std::string resp_last_mod = WideToUtf8(
                QueryWinHttpHeader(http.request, WINHTTP_QUERY_LAST_MODIFIED));
            const bool range_ok = cr.has_value() && cr->start == range_start &&
                                  cr->end == range_end &&
                                  cr->total == meta.total_bytes;
            const bool encoding_ok = IsIdentityContentEncoding(http.request);
            const bool etag_mismatch = IsStrongETag(meta.etag) &&
                                       IsStrongETag(resp_etag) &&
                                       resp_etag != meta.etag;
            const bool lm_mismatch = !IsStrongETag(meta.etag) &&
                                     !meta.last_modified.empty() &&
                                     !resp_last_mod.empty() &&
                                     resp_last_mod != meta.last_modified;
            if (!range_ok || !encoding_ok || etag_mismatch || lm_mismatch) {
              local_mutated = true;
            } else {
              chunk_done = stream_into_chunk(http.request, idx);
            }
          }
        }
        http.Close();
        chunk_permit.ReleaseNow();

        if (local_mutated) {
          mutated.store(true, std::memory_order_release);
          if (control) control->AbortAllHandles();
          conn_limiter_.NotifyAll();
          return;
        }
        if ((control && control->IsStopped()) || failed.load()) return;
        if (chunk_done) {
          completed_chunks.fetch_add(1);
          flush_meta(true);
          emit_chunk_progress(false);
          return;
        }
        const bool recoverable =
            !opened || IsRecoverableHttpStatus(status) || status == 206;
        if (recoverable && attempt < cfg.max_chunk_retries) {
          const int64_t delay = std::min<int64_t>(
              10000, cfg.chunk_retry_delay_ms * (1LL << std::min(attempt, 10)));
          attempt++;
          SleepInterruptible(delay, control, sibling_stopped);
          continue;
        }
        {
          std::lock_guard<std::mutex> lk(coord_mu);
          if (!failed.exchange(true)) {
            fatal_code = opened ? "HTTP_ERROR" : "NETWORK_ERROR";
            fatal_msg =
                opened ? ("Chunk failed with HTTP " + std::to_string(status))
                       : err;
          }
        }
        if (control) control->AbortAllHandles();
        conn_limiter_.NotifyAll();
        return;
      }
    };

    auto worker_loop = [&]() {
      for (;;) {
        if ((control && control->IsStopped()) || sibling_stopped()) {
          return;
        }
        size_t idx = 0;
        {
          std::lock_guard<std::mutex> lk(coord_mu);
          if (pending_indices.empty()) return;
          idx = pending_indices.front();
          pending_indices.pop();
        }
        const int cur_active = active_workers.fetch_add(1) + 1;
        update_peak(cur_active);
        download_chunk_with_retry(idx);
        active_workers.fetch_sub(1);
      }
    };

    emit_chunk_progress(true);
    const int sibling_count =
        probe_http != nullptr
            ? std::max(0, std::min(eff_threads - 1,
                                   static_cast<int>(pending_indices.size())))
            : std::max(0, std::min(eff_threads,
                                   static_cast<int>(pending_indices.size())));
    std::vector<std::thread> workers;
    {
      WorkerJoinGuard join_guard(workers);
      workers.reserve(static_cast<size_t>(sibling_count));
      for (int i = 0; i < sibling_count; ++i) {
        workers.emplace_back(worker_loop);
      }

      if (probe_http != nullptr) {
        const bool ok0 = stream_into_chunk(probe_http->request, 0);
        probe_http->Close();
        if (probe_permit != nullptr) probe_permit->ReleaseNow();
        if (ok0) {
          completed_chunks.fetch_add(1);
          flush_meta(true);
          emit_chunk_progress(false);
        } else if (!(control && control->IsStopped()) && !sibling_stopped()) {
          // 首片读流中途失败，自动交由分片重试逻辑从已落盘偏移续传
          download_chunk_with_retry(0);
        }
        active_workers.fetch_sub(1);
        if (!(control && control->IsStopped()) && !sibling_stopped()) {
          worker_loop();
        }
      }
    }
    flush_meta(true);

    if (control && control->IsStopped()) {
      return make_stopped_outcome();
    }
    if (mutated.load()) {
      *out_mutated = true;
      DownloadOutcome out;
      out.error_code = "REMOTE_FILE_MUTATED";
      out.error_msg = "Remote file mutated during chunked download";
      return out;
    }
    if (failed.load()) {
      DownloadOutcome out;
      out.error_code = fatal_code;
      out.error_msg = fatal_msg;
      return out;
    }
    for (const auto& c : meta.chunks) {
      if (!c.IsComplete()) {
        DownloadOutcome out;
        out.error_code = "DOWNLOAD_INCOMPLETE";
        out.error_msg = "Incomplete partial file";
        return out;
      }
    }

    DownloadOutcome committed = commit_file(
        fs::path(partial_w), 206, meta.content_type, meta.etag,
        meta.last_modified, meta.cache_control, total_chunks > 1, is_resumed,
        total_chunks, std::max(1, peak_workers.load()));
    if (committed.ok) {
      storage_->DeletePartialFiles(key);
    }
    return committed;
  };

  bool has_restarted_after_mutation = false;
  DownloadOutcome attempt_out;

  for (;;) {
    if (control && control->IsStopped()) {
      attempt_out = make_stopped_outcome();
      break;
    }

    // 1. 优先检查有效磁盘断点（即使 forceRefresh == true 也优先复用断点，远端变更由 If-Range 检测）
    if (eff_chunked && eff_resumable) {
      auto saved = storage_->ReadPartialMeta(key);
      const fs::path partial_p(Utf8ToWide(storage_->GetPartialFilePath(key)));
      std::error_code ec;
      const int64_t now = CurrentTimeMs();
      const int64_t ttl_ms = cfg.incomplete_download_ttl_seconds * 1000LL;
      if (saved.has_value() && saved->url == url &&
          fs::exists(partial_p, ec) &&
          static_cast<int64_t>(fs::file_size(partial_p, ec)) ==
              saved->total_bytes &&
          (saved->expires_at_ms <= 0 || now <= saved->expires_at_ms) &&
          (ttl_ms < 0 || (now - saved->updated_at_ms) <= ttl_ms)) {
        bool mutated = false;
        attempt_out = run_chunked(*saved, true, nullptr, nullptr, &mutated);
        if (mutated) {
          storage_->DeletePartialFiles(key);
          if (!has_restarted_after_mutation) {
            has_restarted_after_mutation = true;
            continue;
          }
        }
        break;
      }
    }

    // 2. 若未启用分片下载则单流直下
    if (!eff_chunked) {
      attempt_out = run_single_get(true);
      break;
    }

    // 3. 零额外 RTT 首片探测
    std::map<std::string, std::string> extra;
    extra["Range"] =
        "bytes=0-" + std::to_string(cfg.min_chunked_download_bytes - 1);
    extra["Accept-Encoding"] = "identity";
    if (cfg.respect_http_cache_headers && has_existing) {
      if (!existing_record.etag.empty()) {
        extra["If-None-Match"] = existing_record.etag;
      }
      if (!existing_record.last_modified.empty()) {
        extra["If-Modified-Since"] = existing_record.last_modified;
      }
    }

    if (!conn_limiter_.Acquire(control)) {
      attempt_out = make_stopped_outcome();
      break;
    }
    ScopedConnectionPermit probe_permit(&conn_limiter_, true);
    WinHttpRequestHandle probe_http;
    DWORD probe_status = 0;
    std::string probe_err;
    if (!OpenWinHttpGet(url, cfg.connect_timeout_ms, cfg.read_timeout_ms,
                        cfg.default_headers, req_headers, extra, control,
                        &probe_http, &probe_status, &probe_err)) {
      if (control && control->IsStopped()) {
        attempt_out = make_stopped_outcome();
      } else {
        attempt_out.error_code = "NETWORK_ERROR";
        attempt_out.error_msg = probe_err;
      }
      break;
    }

    if (probe_status == 304 && has_existing) {
      if (auto res304 = try_handle_304(probe_http.request)) {
        attempt_out = std::move(*res304);
        break;
      }
      probe_http.Close();
      probe_permit.ReleaseNow();
      attempt_out = run_single_get(false);
      break;
    }

    if (probe_status == 416) {
      const std::string cr =
          QueryCustomWinHttpHeader(probe_http.request, L"Content-Range");
      if (IsZeroLengthContentRange(cr)) {
        const fs::path empty_tmp =
            fs::path(Utf8ToWide(storage_->GetCacheRootDir(true))) /
            Utf8ToWide(file_stem + "." + UniqueTempSuffix() + ".tmp");
        std::ofstream(empty_tmp, std::ios::binary | std::ios::trunc).close();
        const std::string ct = WideToUtf8(
            QueryWinHttpHeader(probe_http.request, WINHTTP_QUERY_CONTENT_TYPE));
        const std::string et = WideToUtf8(
            QueryWinHttpHeader(probe_http.request, WINHTTP_QUERY_ETAG));
        const std::string lm = WideToUtf8(QueryWinHttpHeader(
            probe_http.request, WINHTTP_QUERY_LAST_MODIFIED));
        const std::string cc = WideToUtf8(QueryWinHttpHeader(
            probe_http.request, WINHTTP_QUERY_CACHE_CONTROL));
        probe_http.Close();
        probe_permit.ReleaseNow();
        attempt_out =
            commit_file(empty_tmp, 200, ct, et, lm, cc, false, false, 1, 1);
        break;
      }
      probe_http.Close();
      probe_permit.ReleaseNow();
      attempt_out = run_single_get(true);
      break;
    }

    if (probe_status == 200) {
      attempt_out = stream_single_handle(probe_http.request, 200, -1);
      break;
    }

    if (probe_status == 206) {
      const auto cr = ParseContentRange(
          QueryCustomWinHttpHeader(probe_http.request, L"Content-Range"));
      if (!cr.has_value() || cr->start != 0 ||
          !IsIdentityContentEncoding(probe_http.request)) {
        probe_http.Close();
        probe_permit.ReleaseNow();
        attempt_out = run_single_get(true);
        break;
      }
      if (cr->end + 1 >= cr->total) {
        attempt_out = stream_single_handle(probe_http.request, 206, cr->total);
        break;
      }

      const std::wstring partial_w =
          Utf8ToWide(storage_->GetPartialFilePath(key));
      if (!PreallocateFile(partial_w, cr->total)) {
        attempt_out.error_code = "DISK_WRITE_ERROR";
        attempt_out.error_msg = "Failed preallocating partial file";
        break;
      }
      const int64_t now = CurrentTimeMs();
      PartialDownloadMeta meta;
      meta.key = key;
      meta.url = url;
      meta.total_bytes = cr->total;
      meta.content_type = WideToUtf8(
          QueryWinHttpHeader(probe_http.request, WINHTTP_QUERY_CONTENT_TYPE));
      meta.etag = WideToUtf8(
          QueryWinHttpHeader(probe_http.request, WINHTTP_QUERY_ETAG));
      meta.last_modified = WideToUtf8(
          QueryWinHttpHeader(probe_http.request, WINHTTP_QUERY_LAST_MODIFIED));
      meta.cache_control = WideToUtf8(
          QueryWinHttpHeader(probe_http.request, WINHTTP_QUERY_CACHE_CONTROL));
      meta.updated_at_ms = now;
      meta.expires_at_ms = now + cfg.incomplete_download_ttl_seconds * 1000LL;
      meta.chunks = PlanChunks(cr->end, cr->total, eff_threads, eff_chunk_size);
      storage_->WritePartialMetaAtomic(meta);

      bool mutated = false;
      attempt_out = run_chunked(std::move(meta), false, &probe_http,
                                &probe_permit, &mutated);
      if (mutated) {
        storage_->DeletePartialFiles(key);
        if (!has_restarted_after_mutation) {
          has_restarted_after_mutation = true;
          continue;
        }
      }
      break;
    }

    attempt_out.error_code = "HTTP_ERROR";
    attempt_out.error_msg = "HTTP status " + std::to_string(probe_status);
    break;
  }

  if (attempt_out.ok) return attempt_out;

  const bool is_canceled = (control && control->canceled.load()) ||
                           attempt_out.error_code == "CANCELED";
  const bool is_paused =
      !is_canceled && ((control && control->paused.load()) ||
                       attempt_out.error_code == "PAUSED");

  if (is_canceled) {
    if (!control || control->delete_partial_on_cancel.load()) {
      storage_->DeletePartialFiles(key);
    }
    if (emit_progress_) {
      emit_progress_(key, url, WireCacheTransferState::kCanceled, 0, -1, "",
                     "Download canceled", 0, 0, 0, 0, false, false);
    }
    attempt_out.error_code = "CANCELED";
    attempt_out.error_msg = "Download canceled";
    return attempt_out;
  }

  if (is_paused) {
    auto meta = storage_->ReadPartialMeta(key);
    if (emit_progress_) {
      emit_progress_(key, url, WireCacheTransferState::kPaused,
                     meta ? meta->DownloadedBytes() : 0,
                     meta ? meta->total_bytes : -1, "", "Download paused", 0, 0,
                     meta ? meta->CompletedChunks() : 0,
                     meta ? static_cast<int64_t>(meta->chunks.size()) : 0,
                     meta && meta->chunks.size() > 1, false);
    }
    attempt_out.error_code = "PAUSED";
    attempt_out.error_msg = "Download paused";
    return attempt_out;
  }

  if (!eff_resumable) storage_->DeletePartialFiles(key);

  if (fallback_on_error && has_existing &&
      attempt_out.error_code != "CHECKSUM_MISMATCH") {
    const WireCacheEntry existing_wire = existing_record.ToWireEntry();
    if (emit_progress_) {
      emit_progress_(key, url, WireCacheTransferState::kCacheHit,
                     existing_wire.size_bytes(), existing_wire.size_bytes(),
                     existing_wire.file_path(), "", 0, 0, 1, 1, false, false);
    }
    DownloadOutcome fb;
    fb.ok = true;
    fb.result = WireCacheFetchResult(
        &existing_wire, WireCacheResultSource::kStaleCacheFallback, nullptr,
        CurrentTimeMs() - start_ms, false, false, 1, 1);
    return fb;
  }

  if (emit_progress_) {
    emit_progress_(key, url, WireCacheTransferState::kFailed, 0, -1, "",
                   attempt_out.error_msg, 0, 0, 0, 0, false, false);
  }
  return attempt_out;
}

}  // namespace xue_hua_navite_cache_manager
