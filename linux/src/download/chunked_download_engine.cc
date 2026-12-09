#include "chunked_download_engine.h"

#include <errno.h>
#include <fcntl.h>
#include <glib.h>
#include <poll.h>
#include <signal.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>
#include <vector>

#include "../model/content_range_info.h"
#include "../model/curl_stream_result.h"
#include "../model/partial_checkpoint.h"
#include "../storage/cache_storage_index.h"
#include "../util/cache_utils.h"
#include "chunked_run_result.h"
#include "connection_semaphore.h"
#include "connection_semaphore_guard.h"
#include "download_control.h"
#include "in_flight_download.h"
#include "speed_tracker.h"
#include "worker_pool.h"

namespace xue_hua_cache {

namespace {

std::mutex g_flight_mutex;
std::map<std::string, std::shared_ptr<InFlightDownload>> g_in_flight;

void EmitProgress(const ProgressEmitter& emitter,
                  const std::string& key,
                  const std::string& url,
                  XueHuaCacheWireCacheTransferState state,
                  int64_t bytes,
                  int64_t total,
                  const std::string& file_path = "",
                  const std::string& error = "",
                  int64_t speed_bps = 0,
                  int64_t active_threads = 0,
                  int64_t completed_chunks = 0,
                  int64_t total_chunks = 0,
                  bool is_chunked = false,
                  bool is_resumed = false) {
  if (emitter) {
    emitter(key, url, state, bytes, total, file_path, error, speed_bps,
            active_threads, completed_chunks, total_chunks, is_chunked,
            is_resumed);
  }
}

bool IsIdentityEncoding(const std::string& content_encoding) {
  const std::string enc = AsciiLower(TrimAscii(content_encoding));
  return enc.empty() || enc == "identity";
}

std::vector<std::pair<std::string, std::string>> BuildBaseHeaders(
    const ConfigSnapshot& cfg,
    const DownloadRequest& request,
    bool include_conditional,
    const LinuxCacheRecord& existing,
    bool has_existing) {
  std::map<std::string, std::pair<std::string, std::string>> merged;
  for (const auto& kv : cfg.default_headers) {
    const std::string clean_name = SanitizeHeaderName(kv.first);
    if (!clean_name.empty()) {
      merged[AsciiLower(clean_name)] =
          std::make_pair(clean_name, SanitizeHeaderValue(kv.second));
    }
  }
  for (const auto& kv : request.headers) {
    const std::string clean_name = SanitizeHeaderName(kv.first);
    if (!clean_name.empty()) {
      merged[AsciiLower(clean_name)] =
          std::make_pair(clean_name, SanitizeHeaderValue(kv.second));
    }
  }
  if (include_conditional && cfg.respect_http && has_existing) {
    if (!existing.etag.empty()) {
      merged["if-none-match"] =
          std::make_pair("If-None-Match", SanitizeHeaderValue(existing.etag));
    }
    if (!existing.last_modified.empty()) {
      merged["if-modified-since"] = std::make_pair(
          "If-Modified-Since", SanitizeHeaderValue(existing.last_modified));
    }
  }
  std::vector<std::pair<std::string, std::string>> out;
  out.reserve(merged.size());
  for (const auto& kv : merged) {
    out.push_back(kv.second);
  }
  return out;
}

/// 通过 `g_spawn_async_with_pipes` 非阻塞拉起 `curl` 并逐块流式回调给调用方。
/// Spawns `curl` asynchronously via `g_spawn_async_with_pipes` with security
/// hardening (`-g`, `--proto =http,https`, `--proto-redir =http,https`, `--`,
/// `--speed-limit 1 --speed-time`), streaming stdout in 64 KB chunks to
/// `on_data`, and unregistering child PIDs before `waitpid` to prevent PID reuse races.
CurlStreamResult StreamViaCurlAsync(
    const std::string& url,
    int connect_timeout_sec,
    int read_timeout_sec,
    const std::vector<std::pair<std::string, std::string>>& headers,
    const std::string& header_path,
    const std::shared_ptr<DownloadControl>& control,
    const std::function<bool(const uint8_t*, size_t, const HttpHeaderMeta&)>&
        on_data,
    const std::function<bool()>& should_stop = nullptr) {
  CurlStreamResult result;
  if ((control && control->IsStopped()) || (should_stop && should_stop())) {
    result.aborted = true;
    result.error = "Download stopped";
    return result;
  }

  if (!GetConnectionSemaphore().Acquire(control, should_stop)) {
    result.aborted = true;
    result.error = "Download stopped";
    return result;
  }
  ConnectionSemaphoreGuard sem_guard;

  std::remove(header_path.c_str());

  std::vector<std::string> args;
  args.push_back("curl");
  args.push_back("-sS");
  args.push_back("-L");
  args.push_back("-g");
  args.push_back("--proto");
  args.push_back("=http,https");
  args.push_back("--proto-redir");
  args.push_back("=http,https");
  args.push_back("--connect-timeout");
  args.push_back(std::to_string(std::max(1, connect_timeout_sec)));
  args.push_back("--speed-limit");
  args.push_back("1");
  args.push_back("--speed-time");
  args.push_back(std::to_string(std::max(1, read_timeout_sec)));
  args.push_back("-D");
  args.push_back(header_path);
  for (const auto& kv : headers) {
    args.push_back("-H");
    args.push_back(kv.first + ": " + kv.second);
  }
  args.push_back("--");
  args.push_back(url);

  std::vector<gchar*> argv;
  argv.reserve(args.size() + 1);
  for (auto& a : args) {
    argv.push_back(const_cast<gchar*>(a.c_str()));
  }
  argv.push_back(nullptr);

  GPid child_pid = 0;
  gint stdout_fd = -1;
  gint stderr_fd = -1;
  GError* spawn_err = nullptr;
  const gboolean spawned = g_spawn_async_with_pipes(
      nullptr, argv.data(), nullptr,
      static_cast<GSpawnFlags>(G_SPAWN_SEARCH_PATH |
                               G_SPAWN_DO_NOT_REAP_CHILD),
      nullptr, nullptr, &child_pid, nullptr, &stdout_fd, &stderr_fd,
      &spawn_err);

  if (!spawned || spawn_err != nullptr) {
    result.error = spawn_err ? spawn_err->message : "Failed to spawn curl";
    if (spawn_err) g_error_free(spawn_err);
    std::remove(header_path.c_str());
    return result;
  }

  if (control) control->RegisterPid(child_pid);

  if (stderr_fd >= 0) {
    const int flags = ::fcntl(stderr_fd, F_GETFL, 0);
    if (flags >= 0) ::fcntl(stderr_fd, F_SETFL, flags | O_NONBLOCK);
  }

  std::vector<uint8_t> buf(kStreamBufferBytes);
  std::string stderr_text;
  bool header_loaded = false;
  bool callback_aborted = false;

  while (stdout_fd >= 0) {
    if ((control && control->IsStopped()) || (should_stop && should_stop())) {
      result.aborted = true;
      ::kill(static_cast<pid_t>(child_pid), SIGTERM);
      break;
    }

    struct pollfd pfd {};
    pfd.fd = stdout_fd;
    pfd.events = POLLIN;
    const int pr = ::poll(&pfd, 1, 100);
    if (pr < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (pr == 0) {
      continue;
    }

    const ssize_t n = ::read(stdout_fd, buf.data(), buf.size());
    if (n > 0) {
      if (!header_loaded) {
        result.headers = ParseHeaderFile(header_path);
        header_loaded = result.headers.parsed;
      }
      result.bytes_received += n;
      if (on_data && !on_data(buf.data(), static_cast<size_t>(n),
                              result.headers)) {
        callback_aborted = true;
        ::kill(static_cast<pid_t>(child_pid), SIGTERM);
        break;
      }
    } else if (n == 0) {
      break;
    } else if (errno == EINTR) {
      continue;
    } else {
      break;
    }
  }

  if (stdout_fd >= 0) ::close(stdout_fd);

  if (stderr_fd >= 0) {
    char err_buf[1024];
    for (;;) {
      const ssize_t n = ::read(stderr_fd, err_buf, sizeof(err_buf));
      if (n > 0) {
        stderr_text.append(err_buf, static_cast<size_t>(n));
      } else {
        break;
      }
    }
    ::close(stderr_fd);
  }

  // Must unregister PID BEFORE waitpid to eliminate PID reuse race with AbortAll().
  if (control) control->UnregisterPid(child_pid);

  int wait_status = 0;
  while (::waitpid(static_cast<pid_t>(child_pid), &wait_status, 0) < 0 &&
         errno == EINTR) {
  }
  g_spawn_close_pid(child_pid);

  const HttpHeaderMeta final_headers = ParseHeaderFile(header_path);
  if (final_headers.parsed) {
    result.headers = final_headers;
  }
  std::remove(header_path.c_str());

  if ((control && control->IsStopped()) || (should_stop && should_stop())) {
    result.aborted = true;
    result.error = "Download stopped";
    return result;
  }

  const bool exited_ok =
      WIFEXITED(wait_status) && (WEXITSTATUS(wait_status) == 0);
  if (callback_aborted) {
    result.ok = false;
    result.error = "Transfer aborted by handler";
    return result;
  }
  if (exited_ok && result.headers.status > 0) {
    result.ok = true;
    return result;
  }

  if (!stderr_text.empty()) {
    result.error = TrimAscii(stderr_text);
  } else if (result.headers.status != 0) {
    result.error = "HTTP status " + std::to_string(result.headers.status);
  } else {
    result.error = "Network download failed";
  }
  return result;
}

/// 提交已下载完成的临时/分片文件到磁盘缓存索引，执行 64 KB 流式哈希校验与配额淘汰。
/// Commits a completed temporary/partial file into the cache index after
/// streaming 64 KB checksum verification and optional quota enforcement.
DownloadOutcome CommitDownloadedFile(const ProgressEmitter& emitter,
                                     const ConfigSnapshot& cfg,
                                     const DownloadRequest& request,
                                     const std::string& key,
                                     const std::string& root_dir,
                                     const std::string& staging_path,
                                     const HttpHeaderMeta& meta,
                                     int64_t start_ms,
                                     bool used_chunked,
                                     bool resumed_from_partial,
                                     int64_t chunk_count,
                                     int64_t threads_used) {
  const std::string checksum_alg_str =
      ChecksumAlgToString(request.checksum_alg);
  std::string computed_hash;
  int64_t file_size = GetFileSizeBytes(staging_path);
  if (file_size < 0) {
    std::remove(staging_path.c_str());
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
        "", "Failed to stat downloaded file");
    return MakeFailure("READ_ERROR", "Failed to stat downloaded file");
  }

  if (request.checksum_alg !=
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE) {
    computed_hash =
        ComputeFileHashStreaming(staging_path, checksum_alg_str, &file_size);
    if (computed_hash.empty()) {
      std::remove(staging_path.c_str());
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
          "", "Failed to hash downloaded file");
      return MakeFailure("READ_ERROR", "Failed to hash downloaded file");
    }
    if (!request.expected_checksum.empty() &&
        AsciiLower(computed_hash) != request.expected_checksum) {
      std::remove(staging_path.c_str());
      DeletePartialFiles(root_dir, key);
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
          "", "Checksum mismatch");
      return MakeFailure("CHECKSUM_MISMATCH", "Checksum verification failed");
    }
  }

  const std::string ext =
      InferExtension(request.url, meta.content_type, request.file_ext);
  const std::string final_path =
      root_dir + "/" + SafeFileStem(key) + "." + ext;
  if (std::rename(staging_path.c_str(), final_path.c_str()) != 0) {
    std::remove(staging_path.c_str());
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
        "", "Failed moving downloaded file into cache");
    return MakeFailure("DISK_WRITE_ERROR",
                       "Failed moving downloaded file into cache");
  }

  std::remove(PartialMetaPath(root_dir, key).c_str());
  std::remove((PartialMetaPath(root_dir, key) + ".tmp").c_str());

  const int64_t now = CurrentTimeMs();
  const auto header_ttl = cfg.respect_http
                              ? ParseMaxAgeSeconds(meta.cache_control)
                              : std::nullopt;
  const int64_t ttl_sec =
      request.has_ttl ? request.ttl_sec
                      : (header_ttl ? *header_ttl : cfg.default_ttl);

  LinuxCacheRecord rec;
  rec.key = key;
  rec.url = request.url;
  rec.file_path = final_path;
  rec.size_bytes = file_size;
  rec.created_at_ms = now;
  rec.last_accessed_at_ms = now;
  rec.expires_at_ms = now + ttl_sec * 1000LL;
  rec.hit_count = 1;
  rec.tag = request.tag;
  rec.mime_type =
      meta.content_type.empty() ? "application/octet-stream" : meta.content_type;
  rec.etag = meta.etag;
  rec.last_modified = meta.last_modified;
  rec.checksum = computed_hash;
  rec.checksum_algorithm = checksum_alg_str;
  rec.pinned = request.pinned;

  UpsertEntry(rec, cfg);

  EmitProgress(
      emitter, key, request.url,
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_COMPLETED,
      rec.size_bytes, rec.size_bytes, rec.file_path, "", 0, 0, chunk_count,
      chunk_count, used_chunked, resumed_from_partial);
  return MakeSuccess(
      rec,
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_NETWORK_DOWNLOAD,
      true, meta.status == 0 ? 200 : meta.status, CurrentTimeMs() - start_ms,
      used_chunked, resumed_from_partial, chunk_count, threads_used);
}

/// 执行单流直下（用于禁用分片、小文件回退、304 幽灵记录恢复或 416 回退场景）。
/// Executes a single-stream download directly to a unique `.tmp` file with
/// streaming progress, truncation detection, and instant pause/cancel support.
DownloadOutcome ExecuteSingleStreamDownload(
    const ProgressEmitter& emitter,
    const ConfigSnapshot& cfg,
    const DownloadRequest& request,
    const std::string& key,
    const std::string& root_dir,
    const LinuxCacheRecord& existing,
    bool has_existing,
    const std::shared_ptr<DownloadControl>& control,
    int64_t start_ms,
    bool allow_conditional = true) {
  const std::string stem = SafeFileStem(key);
  const std::string suffix = UniqueTempSuffix();
  const std::string tmp_path = root_dir + "/" + stem + "." + suffix + ".tmp";
  const std::string hdr_path =
      root_dir + "/" + stem + "." + suffix + ".single.hdr";
  std::remove(tmp_path.c_str());

  const int fd = ::open(tmp_path.c_str(), O_CREAT | O_TRUNC | O_WRONLY, 0644);
  if (fd < 0) {
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
        "", "Failed to open temporary file");
    return MakeFailure("DISK_WRITE_ERROR", "Failed to open temporary file");
  }

  const int connect_sec = std::max(1, (cfg.connect_timeout_ms + 999) / 1000);
  const int read_sec = std::max(1, (cfg.read_timeout_ms + 999) / 1000);
  auto headers = BuildBaseHeaders(cfg, request, allow_conditional, existing,
                                  has_existing);
  UpsertHeader(headers, "Accept-Encoding", "identity");

  SpeedTracker speed;
  int64_t written_bytes = 0;
  int64_t last_emit_ms = 0;
  bool disk_error = false;

  const CurlStreamResult res = StreamViaCurlAsync(
      request.url, connect_sec, read_sec, headers, hdr_path, control,
      [&](const uint8_t* data, size_t len, const HttpHeaderMeta& meta) -> bool {
        if (!WriteAllAtOffset(fd, data, len, written_bytes)) {
          disk_error = true;
          return false;
        }
        written_bytes += static_cast<int64_t>(len);
        speed.AddBytes(static_cast<int64_t>(len));
        const int64_t now = CurrentTimeMs();
        if (now - last_emit_ms >= kProgressThrottleMs) {
          last_emit_ms = now;
          EmitProgress(
              emitter, key, request.url,
              XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_IN_PROGRESS,
              written_bytes, meta.content_length > 0 ? meta.content_length : -1,
              "", "", speed.BytesPerSecond(), 1, 0, 1, false, false);
        }
        return true;
      });
  ::close(fd);

  if (control && control->canceled.load(std::memory_order_acquire)) {
    std::remove(tmp_path.c_str());
    if (control->delete_partial.load(std::memory_order_acquire)) {
      DeletePartialFiles(root_dir, key);
    }
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED, 0, -1,
        "", "Download canceled");
    return MakeFailure("CANCELED", "Download canceled");
  }
  if (control && control->paused.load(std::memory_order_acquire)) {
    std::remove(tmp_path.c_str());
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED,
        written_bytes, res.headers.content_length, "", "Download paused", 0, 0,
        0, 1, false, false);
    return MakeFailure("PAUSED", "Download paused");
  }
  if (disk_error) {
    std::remove(tmp_path.c_str());
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
        "", "Disk write error");
    return MakeFailure("DISK_WRITE_ERROR", "Disk write error");
  }

  if (res.ok && res.headers.status == 304 && allow_conditional && has_existing) {
    std::remove(tmp_path.c_str());
    auto refreshed =
        RefreshEntryOn304(key, existing, request, res.headers, cfg);
    if (!refreshed.has_value()) {
      return ExecuteSingleStreamDownload(emitter, cfg, request, key, root_dir,
                                         existing, false, control, start_ms,
                                         false);
    }
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
        refreshed->size_bytes, refreshed->size_bytes, refreshed->file_path);
    return MakeSuccess(
        *refreshed,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_REVALIDATED, true,
        304, CurrentTimeMs() - start_ms);
  }

  const bool truncated =
      res.headers.content_length > 0 &&
      written_bytes != res.headers.content_length;
  const bool status_ok =
      res.ok && !truncated && res.headers.status >= 200 &&
      res.headers.status <= 299;
  if (!status_ok) {
    std::remove(tmp_path.c_str());
    if (request.fallback_on_error && has_existing) {
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
          existing.size_bytes, existing.size_bytes, existing.file_path);
      return MakeSuccess(
          existing,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_STALE_CACHE_FALLBACK,
          res.headers.status != 0, res.headers.status,
          CurrentTimeMs() - start_ms);
    }
    const std::string err_msg =
        truncated ? "Truncated response body" : res.error;
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
        "", err_msg);
    return MakeFailure(
        res.headers.status >= 400 ? "HTTP_ERROR" : "DOWNLOAD_FAILED", err_msg);
  }

  return CommitDownloadedFile(emitter, cfg, request, key, root_dir, tmp_path,
                              res.headers, start_ms, false, false, 1, 1);
}

/// 严格校验 206 响应头（`Content-Range` 起止偏移与总长、`Content-Encoding`、强 `ETag` 与 `Last-Modified`）。
/// Strictly validates 206 response headers against checkpoint metadata; returns
/// true if the remote resource mutated or violated range framing.
bool HasRemoteResourceMutated(const HttpHeaderMeta& meta,
                              const PartialCheckpoint& cp,
                              int64_t expected_start,
                              int64_t expected_end) {
  if (meta.status == 200 || meta.status == 412 || meta.status == 416) {
    return true;
  }
  if (meta.status == 206) {
    if (!IsIdentityEncoding(meta.content_encoding)) {
      return true;
    }
    const ContentRangeInfo cr = ParseContentRange(meta.content_range);
    if (!cr.valid || cr.is_unsatisfied || cr.start != expected_start ||
        cr.end != expected_end || cr.total != cp.total_bytes) {
      return true;
    }
    if (!cp.etag.empty() && !IsWeakETag(cp.etag) && !meta.etag.empty() &&
        !IsWeakETag(meta.etag) && meta.etag != cp.etag) {
      return true;
    }
    if ((cp.etag.empty() || IsWeakETag(cp.etag)) &&
        !cp.last_modified.empty() && !meta.last_modified.empty() &&
        meta.last_modified != cp.last_modified) {
      return true;
    }
  }
  return false;
}

/// 并发拉取指定索引列表中的未完成分片并通过 POSIX `pwrite` 写入 `<stem>.partial`。
/// Downloads the specified incomplete chunk indices concurrently via POSIX
/// `pwrite` into `<stem>.partial`, with strict 206 validation, sibling abort
/// wakeup, interruptible exponential backoff retries, and checkpoint persistence.
ChunkedRunResult RunChunkedWorkers(
    const ProgressEmitter& emitter,
    const ConfigSnapshot& cfg,
    const DownloadRequest& request,
    const std::string& key,
    const std::string& root_dir,
    int partial_fd,
    PartialCheckpoint& cp,
    std::mutex& cp_mutex,
    const std::vector<size_t>& target_indices,
    int threads,
    bool is_resumed,
    const std::shared_ptr<DownloadControl>& control,
    SpeedTracker& speed,
    std::atomic<int64_t>& total_downloaded_bytes,
    std::atomic<int64_t>& completed_chunks_count,
    std::atomic<int64_t>& active_threads_count,
    std::atomic<int64_t>& last_progress_ms) {
  ChunkedRunResult result;
  std::mutex queue_mutex;
  std::deque<size_t> pending_indices;
  {
    std::lock_guard<std::mutex> lock(cp_mutex);
    for (size_t idx : target_indices) {
      if (idx < cp.chunks.size() && !cp.chunks[idx].done) {
        pending_indices.push_back(idx);
      }
    }
  }
  if (pending_indices.empty()) {
    result.ok = true;
    result.max_threads_used = 0;
    return result;
  }

  const int worker_count = std::min<int>(
      std::max(1, threads), static_cast<int>(pending_indices.size()));
  result.max_threads_used = worker_count;

  std::atomic<bool> failed{false};
  std::atomic<bool> mutated{false};
  std::mutex err_mutex;
  std::string err_code = "DOWNLOAD_FAILED";
  std::string err_msg;
  int err_http_status = 0;

  auto sibling_stopped = [&]() -> bool {
    return failed.load(std::memory_order_acquire) ||
           mutated.load(std::memory_order_acquire);
  };

  const int connect_sec = std::max(1, (cfg.connect_timeout_ms + 999) / 1000);
  const int read_sec = std::max(1, (cfg.read_timeout_ms + 999) / 1000);
  const auto base_headers =
      BuildBaseHeaders(cfg, request, false, LinuxCacheRecord{}, false);
  const std::string if_range_val =
      (!cp.etag.empty() && !IsWeakETag(cp.etag))
          ? cp.etag
          : (!cp.last_modified.empty() ? cp.last_modified : "");
  const int64_t total_chunks = static_cast<int64_t>(cp.chunks.size());
  const std::string stem = SafeFileStem(key);

  auto worker_fn = [&](int worker_id) {
    for (;;) {
      if (control->IsStopped() || sibling_stopped()) {
        return;
      }

      size_t chunk_idx = 0;
      {
        std::lock_guard<std::mutex> lock(queue_mutex);
        if (pending_indices.empty()) return;
        chunk_idx = pending_indices.front();
        pending_indices.pop_front();
      }

      ChunkSpec spec;
      {
        std::lock_guard<std::mutex> lock(cp_mutex);
        spec = cp.chunks[chunk_idx];
      }
      if (spec.done) continue;

      bool chunk_succeeded = false;
      int attempt = 0;
      while (attempt <= cfg.max_chunk_retries) {
        if (control->IsStopped() || sibling_stopped()) {
          return;
        }

        const int64_t req_start = spec.start + spec.written;
        if (req_start > spec.end) {
          chunk_succeeded = true;
          break;
        }

        auto req_headers = base_headers;
        UpsertHeader(req_headers, "Range",
                     "bytes=" + std::to_string(req_start) + "-" +
                         std::to_string(spec.end));
        UpsertHeader(req_headers, "Accept-Encoding", "identity");
        if (!if_range_val.empty()) {
          UpsertHeader(req_headers, "If-Range", if_range_val);
        }

        const std::string hdr_path =
            root_dir + "/" + stem + "." + UniqueTempSuffix() + ".w" +
            std::to_string(worker_id) + ".c" + std::to_string(spec.index) +
            ".a" + std::to_string(attempt) + ".hdr";

        int64_t write_cursor = req_start;
        bool chunk_mutated = false;
        bool disk_err = false;
        bool checked_first_header = false;

        active_threads_count.fetch_add(1, std::memory_order_relaxed);
        const CurlStreamResult res = StreamViaCurlAsync(
            request.url, connect_sec, read_sec, req_headers, hdr_path, control,
            [&](const uint8_t* data, size_t len,
                const HttpHeaderMeta& meta) -> bool {
              if (!checked_first_header && meta.parsed) {
                checked_first_header = true;
                if (HasRemoteResourceMutated(meta, cp, req_start, spec.end)) {
                  chunk_mutated = true;
                  return false;
                }
                if (meta.status != 206) {
                  return false;
                }
              }

              const int64_t max_allowed = spec.end - write_cursor + 1;
              if (max_allowed <= 0) return true;
              const size_t to_write = static_cast<size_t>(
                  std::min<int64_t>(static_cast<int64_t>(len), max_allowed));
              if (!WriteAllAtOffset(partial_fd, data, to_write, write_cursor)) {
                disk_err = true;
                return false;
              }
              write_cursor += static_cast<int64_t>(to_write);
              spec.written = write_cursor - spec.start;
              speed.AddBytes(static_cast<int64_t>(to_write));
              const int64_t total_dl =
                  total_downloaded_bytes.fetch_add(
                      static_cast<int64_t>(to_write),
                      std::memory_order_relaxed) +
                  static_cast<int64_t>(to_write);

              const int64_t now = CurrentTimeMs();
              int64_t prev = last_progress_ms.load(std::memory_order_relaxed);
              if (now - prev >= kProgressThrottleMs &&
                  last_progress_ms.compare_exchange_weak(prev, now)) {
                EmitProgress(
                    emitter, key, request.url,
                    XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_IN_PROGRESS,
                    total_dl, cp.total_bytes, "", "", speed.BytesPerSecond(),
                    active_threads_count.load(std::memory_order_relaxed),
                    completed_chunks_count.load(std::memory_order_relaxed),
                    total_chunks, true, is_resumed);
              }
              return true;
            },
            sibling_stopped);
        active_threads_count.fetch_sub(1, std::memory_order_relaxed);

        {
          std::lock_guard<std::mutex> lock(cp_mutex);
          cp.chunks[chunk_idx].written = spec.written;
          cp.updated_at_ms = CurrentTimeMs();
        }

        if (control->IsStopped()) return;

        if (disk_err) {
          {
            std::lock_guard<std::mutex> lock(err_mutex);
            err_code = "DISK_WRITE_ERROR";
            err_msg = "Failed writing chunk to disk";
          }
          failed.store(true, std::memory_order_release);
          control->AbortAll();
          return;
        }

        if (chunk_mutated ||
            HasRemoteResourceMutated(res.headers, cp, req_start, spec.end)) {
          mutated.store(true, std::memory_order_release);
          control->AbortAll();
          return;
        }

        if (res.ok && res.headers.status == 206 &&
            spec.written >= spec.ExpectedLength()) {
          chunk_succeeded = true;
          break;
        }

        const bool retryable =
            (res.headers.status == 0 || res.headers.status == 408 ||
             res.headers.status == 429 || res.headers.status >= 500 ||
             (res.headers.status == 206 &&
              spec.written < spec.ExpectedLength()));
        if (!retryable || attempt >= cfg.max_chunk_retries) {
          {
            std::lock_guard<std::mutex> lock(err_mutex);
            err_http_status = res.headers.status;
            err_code =
                res.headers.status >= 400 ? "HTTP_ERROR" : "DOWNLOAD_FAILED";
            err_msg = res.error.empty()
                          ? ("Chunk " + std::to_string(spec.index) + " failed")
                          : res.error;
          }
          failed.store(true, std::memory_order_release);
          control->AbortAll();
          return;
        }

        const int64_t delay = std::min<int64_t>(
            kMaxRetryDelayMs,
            static_cast<int64_t>(cfg.chunk_retry_delay_ms) *
                (1LL << std::min(attempt, 10)));
        attempt++;
        control->SleepInterruptible(delay, sibling_stopped);
      }

      if (chunk_succeeded) {
        int64_t done_cnt = 0;
        {
          std::lock_guard<std::mutex> lock(cp_mutex);
          cp.chunks[chunk_idx].written = spec.ExpectedLength();
          cp.chunks[chunk_idx].done = true;
          cp.updated_at_ms = CurrentTimeMs();
          if (request.enable_resumable_download.value_or(
                  cfg.enable_resumable)) {
            SavePartialCheckpoint(root_dir, cp);
          }
          done_cnt = cp.CompletedChunks();
        }
        completed_chunks_count.store(done_cnt, std::memory_order_relaxed);
      }
    }
  };

  std::vector<std::thread> workers;
  workers.reserve(static_cast<size_t>(worker_count));
  for (int i = 0; i < worker_count; ++i) {
    workers.emplace_back(worker_fn, i);
  }
  for (auto& w : workers) {
    if (w.joinable()) w.join();
  }

  if (control->canceled.load(std::memory_order_acquire)) {
    result.canceled = true;
    return result;
  }
  if (control->paused.load(std::memory_order_acquire)) {
    result.paused = true;
    return result;
  }
  if (mutated.load(std::memory_order_acquire)) {
    result.mutated = true;
    return result;
  }
  if (failed.load(std::memory_order_acquire)) {
    std::lock_guard<std::mutex> lock(err_mutex);
    result.http_status = err_http_status;
    result.error_code = err_code;
    result.error_message = err_msg;
    return result;
  }

  result.ok = true;
  return result;
}

/// 执行完整下载管线：缓存命中 -> 磁盘断点续传 -> 首片零额外 RTT 探测 -> 并发/串行分片下载 -> 校验与原子提交。
/// Full download pipeline: cache lookup -> disk checkpoint resume -> zero-extra-RTT
/// first-chunk probe -> parallel (or sequential when threads <= 1) chunk workers
/// -> streaming hash & atomic commit.
DownloadOutcome ExecuteDownload(const ProgressEmitter& emitter,
                                const DownloadRequest& request,
                                const std::string& key,
                                const std::shared_ptr<DownloadControl>& control) {
  const int64_t start_ms = CurrentTimeMs();
  const ConfigSnapshot cfg = ReadConfigSnapshot();

  const LookupForDownloadResult lookup =
      LookupForDownload(key, request, start_ms, true);
  if (lookup.fresh_hit.has_value()) {
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
        lookup.fresh_hit->entry.size_bytes, lookup.fresh_hit->entry.size_bytes,
        lookup.fresh_hit->entry.file_path);
    return *lookup.fresh_hit;
  }
  const LinuxCacheRecord& existing = lookup.existing;
  const bool has_existing = lookup.has_existing;

  if (control->canceled.load(std::memory_order_acquire)) {
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED, 0, -1,
        "", "Download canceled");
    return MakeFailure("CANCELED", "Download canceled");
  }
  if (control->paused.load(std::memory_order_acquire)) {
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED, 0, -1,
        "", "Download paused");
    return MakeFailure("PAUSED", "Download paused");
  }

  EmitProgress(
      emitter, key, request.url,
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_STARTED, 0, -1);

  const std::string root_dir = GetCacheRootDir(true);
  const std::string stem = SafeFileStem(key);
  const bool effective_chunked =
      request.enable_chunked_download.value_or(cfg.enable_chunked);
  const int effective_threads = std::min(
      std::max(1, request.chunk_download_threads.value_or(cfg.chunk_threads)),
      std::max(1, cfg.max_total_connections));
  const int64_t effective_chunk_size = std::max(
      kMinChunkBytes, request.chunk_size_bytes.value_or(cfg.chunk_size_bytes));
  const bool effective_resumable =
      request.enable_resumable_download.value_or(cfg.enable_resumable);

  if (!effective_chunked) {
    return ExecuteSingleStreamDownload(emitter, cfg, request, key, root_dir,
                                       existing, has_existing, control,
                                       start_ms);
  }

  for (int restart_round = 0; restart_round < 2; ++restart_round) {
    const std::string partial_path = PartialFilePath(root_dir, key);
    const std::string meta_path = PartialMetaPath(root_dir, key);

    // 1. Check valid on-disk checkpoint first.
    if (restart_round == 0 && effective_resumable) {
      auto maybe_cp = LoadPartialCheckpoint(meta_path);
      const int64_t now = CurrentTimeMs();
      if (maybe_cp.has_value() && !maybe_cp->IsExpired(now) &&
          maybe_cp->url == request.url &&
          GetFileSizeBytes(partial_path) == maybe_cp->total_bytes) {
        PartialCheckpoint cp = std::move(*maybe_cp);
        const int partial_fd = ::open(partial_path.c_str(), O_RDWR);
        if (partial_fd >= 0) {
          std::mutex cp_mutex;
          SpeedTracker speed;
          std::atomic<int64_t> downloaded_bytes{cp.DownloadedBytes()};
          std::atomic<int64_t> completed_chunks{cp.CompletedChunks()};
          std::atomic<int64_t> active_threads{0};
          std::atomic<int64_t> last_progress_ms{0};

          std::vector<size_t> all_indices;
          all_indices.reserve(cp.chunks.size());
          for (size_t i = 0; i < cp.chunks.size(); ++i) {
            all_indices.push_back(i);
          }

          const ChunkedRunResult run = RunChunkedWorkers(
              emitter, cfg, request, key, root_dir, partial_fd, cp, cp_mutex,
              all_indices, effective_threads, true, control, speed,
              downloaded_bytes, completed_chunks, active_threads,
              last_progress_ms);
          ::close(partial_fd);

          if (run.canceled ||
              control->canceled.load(std::memory_order_acquire)) {
            if (control->delete_partial.load(std::memory_order_acquire)) {
              DeletePartialFiles(root_dir, key);
            } else {
              cp.updated_at_ms = CurrentTimeMs();
              SavePartialCheckpoint(root_dir, cp);
            }
            EmitProgress(
                emitter, key, request.url,
                XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED,
                0, -1, "", "Download canceled");
            return MakeFailure("CANCELED", "Download canceled");
          }
          if (run.paused || control->paused.load(std::memory_order_acquire)) {
            cp.updated_at_ms = CurrentTimeMs();
            SavePartialCheckpoint(root_dir, cp);
            EmitProgress(
                emitter, key, request.url,
                XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED,
                cp.DownloadedBytes(), cp.total_bytes, "", "Download paused", 0,
                0, cp.CompletedChunks(), static_cast<int64_t>(cp.chunks.size()),
                true, true);
            return MakeFailure("PAUSED", "Download paused");
          }
          if (run.mutated) {
            DeletePartialFiles(root_dir, key);
            continue;
          }
          if (!run.ok) {
            if (effective_resumable) {
              cp.updated_at_ms = CurrentTimeMs();
              SavePartialCheckpoint(root_dir, cp);
            } else {
              DeletePartialFiles(root_dir, key);
            }
            if (request.fallback_on_error && has_existing) {
              EmitProgress(
                  emitter, key, request.url,
                  XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
                  existing.size_bytes, existing.size_bytes, existing.file_path);
              return MakeSuccess(
                  existing,
                  XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_STALE_CACHE_FALLBACK,
                  run.http_status != 0, run.http_status,
                  CurrentTimeMs() - start_ms);
            }
            EmitProgress(
                emitter, key, request.url,
                XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED,
                0, -1, "", run.error_message);
            return MakeFailure(run.error_code, run.error_message);
          }

          HttpHeaderMeta final_meta;
          final_meta.status = 206;
          final_meta.etag = cp.etag;
          final_meta.last_modified = cp.last_modified;
          final_meta.content_type = cp.content_type;
          final_meta.cache_control = cp.cache_control;
          return CommitDownloadedFile(
              emitter, cfg, request, key, root_dir, partial_path, final_meta,
              start_ms, true, true, static_cast<int64_t>(cp.chunks.size()),
              std::max<int64_t>(1, run.max_threads_used));
        }
      } else if (maybe_cp.has_value() && maybe_cp->IsExpired(now)) {
        DeletePartialFiles(root_dir, key);
      }
    }

    // 2. Zero-extra-RTT First-Chunk Range Probe.
    const int64_t probe_end = std::max<int64_t>(0, cfg.min_chunked_bytes - 1);
    auto probe_headers =
        BuildBaseHeaders(cfg, request, true, existing, has_existing);
    UpsertHeader(probe_headers, "Range",
                 "bytes=0-" + std::to_string(probe_end));
    UpsertHeader(probe_headers, "Accept-Encoding", "identity");

    const std::string suffix = UniqueTempSuffix();
    const std::string probe_tmp_path =
        root_dir + "/" + stem + "." + suffix + ".probe.tmp";
    const std::string probe_hdr_path =
        root_dir + "/" + stem + "." + suffix + ".probe.hdr";
    std::remove(probe_tmp_path.c_str());

    const int connect_sec = std::max(1, (cfg.connect_timeout_ms + 999) / 1000);
    const int read_sec = std::max(1, (cfg.read_timeout_ms + 999) / 1000);

    SpeedTracker speed;
    int64_t probe_written = 0;
    bool probe_disk_err = false;
    bool initialized_target = false;
    bool multi_chunk_started = false;
    bool deferred_sequential_siblings = false;
    int probe_tmp_fd = -1;
    int partial_fd = -1;

    PartialCheckpoint cp;
    std::mutex cp_mutex;
    std::atomic<int64_t> downloaded_bytes{0};
    std::atomic<int64_t> completed_chunks{0};
    std::atomic<int64_t> active_threads{0};
    std::atomic<int64_t> last_progress_ms{0};
    ChunkedRunResult sibling_result;
    std::thread sibling_thread;

    const CurlStreamResult probe = StreamViaCurlAsync(
        request.url, connect_sec, read_sec, probe_headers, probe_hdr_path,
        control,
        [&](const uint8_t* data, size_t len,
            const HttpHeaderMeta& meta) -> bool {
          if (!initialized_target) {
            initialized_target = true;
            if (meta.parsed && meta.status == 206 &&
                IsIdentityEncoding(meta.content_encoding)) {
              const ContentRangeInfo cr = ParseContentRange(meta.content_range);
              if (cr.valid && !cr.is_unsatisfied && cr.start == 0 &&
                  cr.total > cfg.min_chunked_bytes && cr.end + 1 < cr.total) {
                DeletePartialFiles(root_dir, key);
                partial_fd = ::open(partial_path.c_str(),
                                    O_CREAT | O_TRUNC | O_RDWR, 0644);
                if (partial_fd < 0 ||
                    ::ftruncate(partial_fd, static_cast<off_t>(cr.total)) !=
                        0) {
                  if (partial_fd >= 0) {
                    ::close(partial_fd);
                    partial_fd = -1;
                  }
                  DeletePartialFiles(root_dir, key);
                  probe_disk_err = true;
                  return false;
                }

                const int64_t now = CurrentTimeMs();
                cp.key = key;
                cp.url = request.url;
                cp.total_bytes = cr.total;
                cp.etag = meta.etag;
                cp.last_modified = meta.last_modified;
                cp.content_type = meta.content_type;
                cp.cache_control = meta.cache_control;
                cp.updated_at_ms = now;
                cp.expires_at_ms = cfg.incomplete_ttl_sec > 0
                                       ? now + cfg.incomplete_ttl_sec * 1000LL
                                       : 0;
                cp.chunks = BuildChunkPlan(
                    cr.total, cr.end, effective_chunk_size, effective_threads);
                if (effective_resumable) {
                  SavePartialCheckpoint(root_dir, cp);
                }

                multi_chunk_started = true;
                active_threads.fetch_add(1, std::memory_order_relaxed);

                std::vector<size_t> sibling_indices;
                for (size_t i = 1; i < cp.chunks.size(); ++i) {
                  sibling_indices.push_back(i);
                }
                if (!sibling_indices.empty()) {
                  if (effective_threads <= 1) {
                    // Single-thread mode: run remaining chunks sequentially after Chunk 0.
                    deferred_sequential_siblings = true;
                    sibling_result.ok = true;
                    sibling_result.max_threads_used = 0;
                  } else {
                    const int sibling_threads = effective_threads - 1;
                    sibling_thread = std::thread([&, sibling_indices =
                                                         std::move(
                                                             sibling_indices),
                                                  sibling_threads]() {
                      sibling_result = RunChunkedWorkers(
                          emitter, cfg, request, key, root_dir, partial_fd, cp,
                          cp_mutex, sibling_indices, sibling_threads, false,
                          control, speed, downloaded_bytes, completed_chunks,
                          active_threads, last_progress_ms);
                    });
                  }
                } else {
                  sibling_result.ok = true;
                  sibling_result.max_threads_used = 0;
                }
              }
            }

            if (!multi_chunk_started) {
              probe_tmp_fd = ::open(probe_tmp_path.c_str(),
                                    O_CREAT | O_TRUNC | O_WRONLY, 0644);
              if (probe_tmp_fd < 0) {
                probe_disk_err = true;
                return false;
              }
            }
          }

          if (multi_chunk_started) {
            const int64_t c0_len = cp.chunks[0].ExpectedLength();
            const int64_t max_allowed = c0_len - probe_written;
            if (max_allowed <= 0) return true;
            const size_t to_write = static_cast<size_t>(
                std::min<int64_t>(static_cast<int64_t>(len), max_allowed));
            if (!WriteAllAtOffset(partial_fd, data, to_write, probe_written)) {
              probe_disk_err = true;
              return false;
            }
            probe_written += static_cast<int64_t>(to_write);
            {
              std::lock_guard<std::mutex> lock(cp_mutex);
              cp.chunks[0].written = probe_written;
              cp.updated_at_ms = CurrentTimeMs();
            }
            speed.AddBytes(static_cast<int64_t>(to_write));
            const int64_t total_dl =
                downloaded_bytes.fetch_add(static_cast<int64_t>(to_write),
                                           std::memory_order_relaxed) +
                static_cast<int64_t>(to_write);

            const int64_t now = CurrentTimeMs();
            int64_t prev = last_progress_ms.load(std::memory_order_relaxed);
            if (now - prev >= kProgressThrottleMs &&
                last_progress_ms.compare_exchange_weak(prev, now)) {
              EmitProgress(
                  emitter, key, request.url,
                  XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_IN_PROGRESS,
                  total_dl, cp.total_bytes, "", "", speed.BytesPerSecond(),
                  active_threads.load(std::memory_order_relaxed),
                  completed_chunks.load(std::memory_order_relaxed),
                  static_cast<int64_t>(cp.chunks.size()), true, false);
            }
            return true;
          }

          if (!WriteAllAtOffset(probe_tmp_fd, data, len, probe_written)) {
            probe_disk_err = true;
            return false;
          }
          probe_written += static_cast<int64_t>(len);
          speed.AddBytes(static_cast<int64_t>(len));
          const int64_t now = CurrentTimeMs();
          int64_t prev = last_progress_ms.load(std::memory_order_relaxed);
          if (now - prev >= kProgressThrottleMs &&
              last_progress_ms.compare_exchange_weak(prev, now)) {
            int64_t total_hint = meta.content_length;
            if (meta.status == 206) {
              const ContentRangeInfo cr = ParseContentRange(meta.content_range);
              if (cr.valid && cr.total > 0) total_hint = cr.total;
            }
            EmitProgress(
                emitter, key, request.url,
                XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_IN_PROGRESS,
                probe_written, total_hint > 0 ? total_hint : -1, "", "",
                speed.BytesPerSecond(), 1, 0, 1, false, false);
          }
          return true;
        });

    if (probe_tmp_fd >= 0) {
      ::close(probe_tmp_fd);
      probe_tmp_fd = -1;
    }

    if (multi_chunk_started) {
      active_threads.fetch_sub(1, std::memory_order_relaxed);

      const int64_t c0_len = cp.chunks[0].ExpectedLength();
      ChunkedRunResult c0_retry;
      c0_retry.ok = true;
      c0_retry.max_threads_used = 0;

      if (probe_disk_err) {
        control->AbortAll();
      } else if (probe.ok && probe.headers.status == 206 &&
                 probe_written >= c0_len) {
        int64_t done_cnt = 0;
        {
          std::lock_guard<std::mutex> lock(cp_mutex);
          cp.chunks[0].written = c0_len;
          cp.chunks[0].done = true;
          cp.updated_at_ms = CurrentTimeMs();
          if (effective_resumable) {
            SavePartialCheckpoint(root_dir, cp);
          }
          done_cnt = cp.CompletedChunks();
        }
        completed_chunks.store(done_cnt, std::memory_order_relaxed);
      } else if (!control->IsStopped()) {
        {
          std::lock_guard<std::mutex> lock(cp_mutex);
          cp.chunks[0].written = std::min(probe_written, c0_len);
          cp.chunks[0].done = false;
          cp.updated_at_ms = CurrentTimeMs();
        }
        c0_retry = RunChunkedWorkers(
            emitter, cfg, request, key, root_dir, partial_fd, cp, cp_mutex,
            std::vector<size_t>{0}, 1, false, control, speed, downloaded_bytes,
            completed_chunks, active_threads, last_progress_ms);
      }

      if (deferred_sequential_siblings && !probe_disk_err && c0_retry.ok &&
          !control->IsStopped()) {
        std::vector<size_t> sibling_indices;
        for (size_t i = 1; i < cp.chunks.size(); ++i) {
          sibling_indices.push_back(i);
        }
        sibling_result = RunChunkedWorkers(
            emitter, cfg, request, key, root_dir, partial_fd, cp, cp_mutex,
            sibling_indices, 1, false, control, speed, downloaded_bytes,
            completed_chunks, active_threads, last_progress_ms);
      }

      if (sibling_thread.joinable()) {
        sibling_thread.join();
      }
      if (partial_fd >= 0) {
        ::close(partial_fd);
        partial_fd = -1;
      }

      if (control->canceled.load(std::memory_order_acquire) ||
          sibling_result.canceled || c0_retry.canceled) {
        if (control->delete_partial.load(std::memory_order_acquire)) {
          DeletePartialFiles(root_dir, key);
        } else if (effective_resumable) {
          cp.updated_at_ms = CurrentTimeMs();
          SavePartialCheckpoint(root_dir, cp);
        }
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED, 0,
            -1, "", "Download canceled");
        return MakeFailure("CANCELED", "Download canceled");
      }
      if (control->paused.load(std::memory_order_acquire) ||
          sibling_result.paused || c0_retry.paused) {
        cp.updated_at_ms = CurrentTimeMs();
        if (effective_resumable) SavePartialCheckpoint(root_dir, cp);
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED,
            cp.DownloadedBytes(), cp.total_bytes, "", "Download paused", 0, 0,
            cp.CompletedChunks(), static_cast<int64_t>(cp.chunks.size()), true,
            false);
        return MakeFailure("PAUSED", "Download paused");
      }
      if (sibling_result.mutated || c0_retry.mutated) {
        DeletePartialFiles(root_dir, key);
        continue;
      }
      if (probe_disk_err || !sibling_result.ok || !c0_retry.ok) {
        if (effective_resumable) {
          cp.updated_at_ms = CurrentTimeMs();
          SavePartialCheckpoint(root_dir, cp);
        } else {
          DeletePartialFiles(root_dir, key);
        }
        const int err_status =
            !sibling_result.ok ? sibling_result.http_status
                               : c0_retry.http_status;
        const std::string err_code =
            probe_disk_err
                ? "DISK_WRITE_ERROR"
                : (!sibling_result.ok ? sibling_result.error_code
                                      : c0_retry.error_code);
        const std::string err_msg =
            probe_disk_err
                ? "Disk write error"
                : (!sibling_result.ok ? sibling_result.error_message
                                      : c0_retry.error_message);
        if (request.fallback_on_error && has_existing) {
          EmitProgress(
              emitter, key, request.url,
              XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
              existing.size_bytes, existing.size_bytes, existing.file_path);
          return MakeSuccess(
              existing,
              XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_STALE_CACHE_FALLBACK,
              err_status != 0, err_status, CurrentTimeMs() - start_ms);
        }
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0,
            -1, "", err_msg);
        return MakeFailure(err_code, err_msg);
      }

      HttpHeaderMeta final_meta = probe.headers;
      final_meta.status = 206;
      if (final_meta.etag.empty()) final_meta.etag = cp.etag;
      if (final_meta.last_modified.empty()) {
        final_meta.last_modified = cp.last_modified;
      }
      if (final_meta.content_type.empty()) {
        final_meta.content_type = cp.content_type;
      }
      if (final_meta.cache_control.empty()) {
        final_meta.cache_control = cp.cache_control;
      }
      const int64_t peak_threads =
          deferred_sequential_siblings
              ? 1
              : std::max<int64_t>(1, 1 + sibling_result.max_threads_used);
      return CommitDownloadedFile(
          emitter, cfg, request, key, root_dir, partial_path, final_meta,
          start_ms, true, false, static_cast<int64_t>(cp.chunks.size()),
          peak_threads);
    }

    if (control->canceled.load(std::memory_order_acquire)) {
      std::remove(probe_tmp_path.c_str());
      if (control->delete_partial.load(std::memory_order_acquire)) {
        DeletePartialFiles(root_dir, key);
      }
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED, 0,
          -1, "", "Download canceled");
      return MakeFailure("CANCELED", "Download canceled");
    }
    if (control->paused.load(std::memory_order_acquire)) {
      std::remove(probe_tmp_path.c_str());
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED,
          probe_written, -1, "", "Download paused");
      return MakeFailure("PAUSED", "Download paused");
    }
    if (probe_disk_err) {
      std::remove(probe_tmp_path.c_str());
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
          "", "Disk write error");
      return MakeFailure("DISK_WRITE_ERROR", "Disk write error");
    }

    if (probe.ok && probe.headers.status == 304 && has_existing) {
      std::remove(probe_tmp_path.c_str());
      auto refreshed =
          RefreshEntryOn304(key, existing, request, probe.headers, cfg);
      if (!refreshed.has_value()) {
        return ExecuteSingleStreamDownload(emitter, cfg, request, key, root_dir,
                                           existing, false, control, start_ms,
                                           false);
      }
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
          refreshed->size_bytes, refreshed->size_bytes, refreshed->file_path);
      return MakeSuccess(
          *refreshed,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_REVALIDATED,
          true, 304, CurrentTimeMs() - start_ms);
    }

    if (probe.ok && probe.headers.status == 200) {
      if (probe.headers.content_length > 0 &&
          probe_written != probe.headers.content_length) {
        std::remove(probe_tmp_path.c_str());
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0,
            -1, "", "Truncated response body");
        return MakeFailure("DOWNLOAD_FAILED", "Truncated response body");
      }
      if (!initialized_target) {
        const int empty_fd =
            ::open(probe_tmp_path.c_str(), O_CREAT | O_TRUNC | O_WRONLY, 0644);
        if (empty_fd >= 0) ::close(empty_fd);
      }
      return CommitDownloadedFile(emitter, cfg, request, key, root_dir,
                                  probe_tmp_path, probe.headers, start_ms,
                                  false, false, 1, 1);
    }

    if (probe.headers.status == 416) {
      const ContentRangeInfo cr = ParseContentRange(probe.headers.content_range);
      if (cr.valid && cr.is_unsatisfied && cr.total == 0) {
        const int empty_fd =
            ::open(probe_tmp_path.c_str(), O_CREAT | O_TRUNC | O_WRONLY, 0644);
        if (empty_fd >= 0) {
          ::close(empty_fd);
          HttpHeaderMeta empty_meta = probe.headers;
          empty_meta.status = 200;
          return CommitDownloadedFile(emitter, cfg, request, key, root_dir,
                                      probe_tmp_path, empty_meta, start_ms,
                                      false, false, 1, 1);
        }
      }
      std::remove(probe_tmp_path.c_str());
      return ExecuteSingleStreamDownload(emitter, cfg, request, key, root_dir,
                                         existing, has_existing, control,
                                         start_ms);
    }

    if (probe.ok && probe.headers.status == 206) {
      const ContentRangeInfo cr = ParseContentRange(probe.headers.content_range);
      if (!cr.valid || cr.is_unsatisfied || cr.start != 0 || cr.total <= 0 ||
          !IsIdentityEncoding(probe.headers.content_encoding)) {
        std::remove(probe_tmp_path.c_str());
        return ExecuteSingleStreamDownload(emitter, cfg, request, key, root_dir,
                                           existing, has_existing, control,
                                           start_ms);
      }
      if (cr.end + 1 >= cr.total || cr.total <= cfg.min_chunked_bytes) {
        if (probe_written != cr.total) {
          std::remove(probe_tmp_path.c_str());
          EmitProgress(
              emitter, key, request.url,
              XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0,
              -1, "", "Truncated response body");
          return MakeFailure("DOWNLOAD_FAILED", "Truncated response body");
        }
        return CommitDownloadedFile(emitter, cfg, request, key, root_dir,
                                    probe_tmp_path, probe.headers, start_ms,
                                    false, false, 1, 1);
      }
      DeletePartialFiles(root_dir, key);
      if (std::rename(probe_tmp_path.c_str(), partial_path.c_str()) != 0) {
        std::remove(probe_tmp_path.c_str());
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0,
            -1, "", "Failed preparing partial file");
        return MakeFailure("DISK_WRITE_ERROR", "Failed preparing partial file");
      }
      const int fd = ::open(partial_path.c_str(), O_RDWR);
      if (fd < 0 || ::ftruncate(fd, static_cast<off_t>(cr.total)) != 0) {
        if (fd >= 0) ::close(fd);
        DeletePartialFiles(root_dir, key);
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0,
            -1, "", "Failed preallocating partial file");
        return MakeFailure("DISK_WRITE_ERROR",
                           "Failed preallocating partial file");
      }
      const int64_t now = CurrentTimeMs();
      cp = PartialCheckpoint{};
      cp.key = key;
      cp.url = request.url;
      cp.total_bytes = cr.total;
      cp.etag = probe.headers.etag;
      cp.last_modified = probe.headers.last_modified;
      cp.content_type = probe.headers.content_type;
      cp.cache_control = probe.headers.cache_control;
      cp.updated_at_ms = now;
      cp.expires_at_ms =
          cfg.incomplete_ttl_sec > 0 ? now + cfg.incomplete_ttl_sec * 1000LL : 0;
      cp.chunks = BuildChunkPlan(cr.total, cr.end, effective_chunk_size,
                                 effective_threads);
      if (!cp.chunks.empty()) {
        cp.chunks[0].written =
            std::min(probe_written, cp.chunks[0].ExpectedLength());
        cp.chunks[0].done =
            (cp.chunks[0].written >= cp.chunks[0].ExpectedLength());
      }
      if (effective_resumable) SavePartialCheckpoint(root_dir, cp);

      std::vector<size_t> all_indices;
      for (size_t i = 0; i < cp.chunks.size(); ++i) all_indices.push_back(i);
      downloaded_bytes.store(cp.DownloadedBytes(), std::memory_order_relaxed);
      completed_chunks.store(cp.CompletedChunks(), std::memory_order_relaxed);
      active_threads.store(0, std::memory_order_relaxed);

      const ChunkedRunResult run = RunChunkedWorkers(
          emitter, cfg, request, key, root_dir, fd, cp, cp_mutex, all_indices,
          effective_threads, false, control, speed, downloaded_bytes,
          completed_chunks, active_threads, last_progress_ms);
      ::close(fd);

      if (run.canceled || control->canceled.load(std::memory_order_acquire)) {
        if (control->delete_partial.load(std::memory_order_acquire)) {
          DeletePartialFiles(root_dir, key);
        } else if (effective_resumable) {
          cp.updated_at_ms = CurrentTimeMs();
          SavePartialCheckpoint(root_dir, cp);
        }
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED, 0,
            -1, "", "Download canceled");
        return MakeFailure("CANCELED", "Download canceled");
      }
      if (run.paused || control->paused.load(std::memory_order_acquire)) {
        cp.updated_at_ms = CurrentTimeMs();
        if (effective_resumable) SavePartialCheckpoint(root_dir, cp);
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED,
            cp.DownloadedBytes(), cp.total_bytes, "", "Download paused", 0, 0,
            cp.CompletedChunks(), static_cast<int64_t>(cp.chunks.size()), true,
            false);
        return MakeFailure("PAUSED", "Download paused");
      }
      if (run.mutated) {
        DeletePartialFiles(root_dir, key);
        continue;
      }
      if (!run.ok) {
        if (effective_resumable) {
          cp.updated_at_ms = CurrentTimeMs();
          SavePartialCheckpoint(root_dir, cp);
        } else {
          DeletePartialFiles(root_dir, key);
        }
        if (request.fallback_on_error && has_existing) {
          EmitProgress(
              emitter, key, request.url,
              XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
              existing.size_bytes, existing.size_bytes, existing.file_path);
          return MakeSuccess(
              existing,
              XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_STALE_CACHE_FALLBACK,
              run.http_status != 0, run.http_status,
              CurrentTimeMs() - start_ms);
        }
        EmitProgress(
            emitter, key, request.url,
            XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0,
            -1, "", run.error_message);
        return MakeFailure(run.error_code, run.error_message);
      }
      return CommitDownloadedFile(
          emitter, cfg, request, key, root_dir, partial_path, probe.headers,
          start_ms, true, false, static_cast<int64_t>(cp.chunks.size()),
          std::max<int64_t>(1, run.max_threads_used));
    }

    std::remove(probe_tmp_path.c_str());
    if (request.fallback_on_error && has_existing) {
      EmitProgress(
          emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
          existing.size_bytes, existing.size_bytes, existing.file_path);
      return MakeSuccess(
          existing,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_STALE_CACHE_FALLBACK,
          probe.headers.status != 0, probe.headers.status,
          CurrentTimeMs() - start_ms);
    }
    EmitProgress(
        emitter, key, request.url,
        XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1,
        "", probe.error);
    return MakeFailure(
        probe.headers.status >= 400 ? "HTTP_ERROR" : "DOWNLOAD_FAILED",
        probe.error);
  }

  EmitProgress(
      emitter, key, request.url,
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_FAILED, 0, -1, "",
      "Remote resource changed repeatedly during chunked transfer");
  return MakeFailure(
      "DOWNLOAD_FAILED",
      "Remote resource changed repeatedly during chunked transfer");
}

void FinishInFlight(const std::string& key,
                    const std::shared_ptr<InFlightDownload>& state,
                    const DownloadOutcome& outcome) {
  std::vector<std::function<void(const DownloadOutcome&)>> waiters;
  std::vector<PendingDownloadRequest> pending;
  {
    std::lock_guard<std::mutex> lock(g_flight_mutex);
    auto it = g_in_flight.find(key);
    if (it != g_in_flight.end() && it->second == state) {
      waiters.swap(it->second->waiters);
      pending.swap(it->second->pending_after_stop);
      g_in_flight.erase(it);
    } else if (state) {
      waiters.swap(state->waiters);
      pending.swap(state->pending_after_stop);
    }
  }
  for (const auto& waiter : waiters) {
    waiter(outcome);
  }
  for (auto& p : pending) {
    ScheduleDownload(p.request, std::move(p.progress_emitter),
                     std::move(p.callback));
  }
}

}  // namespace

std::set<std::string> GetActiveDownloadKeys() {
  std::set<std::string> keys;
  std::lock_guard<std::mutex> lock(g_flight_mutex);
  for (const auto& kv : g_in_flight) {
    keys.insert(kv.first);
  }
  return keys;
}

void ScheduleDownload(const DownloadRequest& request,
                      ProgressEmitter progress_emitter,
                      std::function<void(const DownloadOutcome&)> callback) {
  if (request.url.empty()) {
    callback(MakeFailure("INVALID_URL", "URL is required"));
    return;
  }

  const std::string key = ResolveKey(request.url, request.custom_key);
  if (!request.force_refresh) {
    const LookupForDownloadResult early =
        LookupForDownload(key, request, CurrentTimeMs(), false);
    if (early.fresh_hit.has_value()) {
      EmitProgress(
          progress_emitter, key, request.url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
          early.fresh_hit->entry.size_bytes, early.fresh_hit->entry.size_bytes,
          early.fresh_hit->entry.file_path);
      callback(*early.fresh_hit);
      return;
    }
  }

  std::shared_ptr<InFlightDownload> state;
  {
    std::lock_guard<std::mutex> lock(g_flight_mutex);
    auto existing = g_in_flight.find(key);
    if (existing != g_in_flight.end()) {
      if (existing->second->control && existing->second->control->IsStopped()) {
        existing->second->pending_after_stop.push_back(
            PendingDownloadRequest{request, std::move(progress_emitter),
                                   std::move(callback)});
      } else {
        existing->second->waiters.push_back(std::move(callback));
      }
      return;
    }
    state = std::make_shared<InFlightDownload>();
    state->waiters.push_back(std::move(callback));
    g_in_flight[key] = state;
  }

  const bool queued =
      GetDownloadPool().Post([request, key, state, progress_emitter]() {
        DownloadOutcome outcome;
        try {
          if (state->control->canceled.load(std::memory_order_acquire)) {
            outcome = MakeFailure("CANCELED", "Download canceled");
            EmitProgress(
                progress_emitter, key, request.url,
                XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CANCELED,
                0, -1, "", "Download canceled");
          } else if (state->control->paused.load(std::memory_order_acquire)) {
            outcome = MakeFailure("PAUSED", "Download paused");
            EmitProgress(
                progress_emitter, key, request.url,
                XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_PAUSED,
                0, -1, "", "Download paused");
          } else {
            outcome = ExecuteDownload(progress_emitter, request, key,
                                      state->control);
          }
        } catch (const std::exception& ex) {
          outcome = MakeFailure("DOWNLOAD_FAILED", ex.what());
        } catch (...) {
          outcome = MakeFailure("DOWNLOAD_FAILED", "Download failed");
        }
        FinishInFlight(key, state, outcome);
      });
  if (!queued) {
    FinishInFlight(key, state,
                   MakeFailure("DOWNLOAD_FAILED", "Download pool is stopping"));
  }
}

bool CancelInFlightDownload(const std::string& key_or_url,
                            bool delete_partial) {
  const std::string sha_key = ComputeGLibHash(
      reinterpret_cast<const uint8_t*>(key_or_url.data()), key_or_url.size(),
      "sha256");
  bool canceled = false;
  {
    std::lock_guard<std::mutex> lock(g_flight_mutex);
    auto it = g_in_flight.find(key_or_url);
    if (it == g_in_flight.end()) {
      it = g_in_flight.find(sha_key);
    }
    if (it != g_in_flight.end() && it->second && it->second->control) {
      it->second->control->RequestCancel(delete_partial);
      canceled = true;
    }
  }
  if (!canceled && delete_partial && !key_or_url.empty()) {
    const std::string root_dir = GetCacheRootDir(false);
    GetIoPool().Post([root_dir, key_or_url, sha_key]() {
      const std::set<std::string> active = GetActiveDownloadKeys();
      auto is_active = [&active](const std::string& candidate) -> bool {
        if (active.find(candidate) != active.end()) return true;
        const std::string stem = SafeFileStem(candidate);
        for (const auto& k : active) {
          if (SafeFileStem(k) == stem) return true;
        }
        return false;
      };
      if (!is_active(key_or_url)) {
        DeletePartialFiles(root_dir, key_or_url);
      }
      if (!is_active(sha_key)) {
        DeletePartialFiles(root_dir, sha_key);
      }
    });
  }
  return canceled;
}

bool PauseInFlightDownload(const std::string& key_or_url) {
  const std::string sha_key = ComputeGLibHash(
      reinterpret_cast<const uint8_t*>(key_or_url.data()), key_or_url.size(),
      "sha256");
  std::lock_guard<std::mutex> lock(g_flight_mutex);
  auto it = g_in_flight.find(key_or_url);
  if (it == g_in_flight.end()) {
    it = g_in_flight.find(sha_key);
  }
  if (it != g_in_flight.end() && it->second && it->second->control) {
    it->second->control->RequestPause();
    return true;
  }
  return false;
}

void AbortAllInFlightDownloads() {
  std::vector<std::shared_ptr<DownloadControl>> controls;
  {
    std::lock_guard<std::mutex> lock(g_flight_mutex);
    for (const auto& kv : g_in_flight) {
      if (kv.second && kv.second->control) {
        controls.push_back(kv.second->control);
      }
    }
  }
  for (const auto& ctrl : controls) {
    ctrl->RequestCancel(false);
  }
  GetConnectionSemaphore().NotifyAll();
}

}  // namespace xue_hua_cache
