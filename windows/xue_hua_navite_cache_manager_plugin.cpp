#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "xue_hua_navite_cache_manager_plugin.h"
#include "src/cache_utils.h"

#include <windows.h>
#include <objbase.h>

#include <flutter/plugin_registrar_windows.h>

#include <filesystem>
#include <fstream>
#include <memory>
#include <utility>

namespace fs = std::filesystem;

namespace xue_hua_navite_cache_manager {

namespace {

constexpr UINT kPlatformTaskMessage = WM_APP + 0x351;

template <typename Registrar>
auto PostWithRegistrar(Registrar* registrar, std::function<void()>& task, int)
    -> decltype(registrar->PostPlatformThreadTask(task), bool()) {
  registrar->PostPlatformThreadTask(std::move(task));
  return true;
}

template <typename Registrar>
bool PostWithRegistrar(Registrar*, std::function<void()>&, long) {
  return false;
}

LRESULT CALLBACK PlatformThreadWndProc(HWND hwnd,
                                       UINT message,
                                       WPARAM wparam,
                                       LPARAM lparam) {
  if (message == kPlatformTaskMessage) {
    std::unique_ptr<std::function<void()>> task(
        reinterpret_cast<std::function<void()>*>(lparam));
    if (task && *task) {
      try {
        (*task)();
      } catch (...) {
      }
    }
    return 0;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

}  // namespace

struct XueHuaNaviteCacheManagerPlugin::EventDispatchState {
  std::mutex mu;
  bool alive = true;
  std::shared_ptr<CacheProgressFlutterApi> flutter_api;
};

// static
void XueHuaNaviteCacheManagerPlugin::RegisterWithRegistrar(
    flutter::PluginRegistrarWindows* registrar) {
  auto plugin = std::make_unique<XueHuaNaviteCacheManagerPlugin>(registrar);
  CacheHostApi::SetUp(registrar->messenger(), plugin.get());
  registrar->AddPlugin(std::move(plugin));
}

XueHuaNaviteCacheManagerPlugin::XueHuaNaviteCacheManagerPlugin(
    flutter::PluginRegistrarWindows* registrar)
    : registrar_(registrar),
      event_state_(std::make_shared<EventDispatchState>()) {
  if (registrar_ != nullptr) {
    event_state_->flutter_api =
        std::make_shared<CacheProgressFlutterApi>(registrar_->messenger());
  }
  StartPlatformDispatcher();
  storage_ = std::make_unique<CacheStorageIndex>([this](const std::string& key) {
    return download_engine_ && download_engine_->IsKeyActive(key);
  });
  download_engine_ = std::make_unique<ChunkedDownloadEngine>(
      storage_.get(),
      [this](const std::string& key, const std::string& url,
             WireCacheTransferState state, int64_t bytes_received,
             int64_t total_bytes, const std::string& file_path,
             const std::string& error_message, int64_t speed_bps,
             int64_t active_threads, int64_t completed_chunks,
             int64_t total_chunks, bool is_chunked, bool is_resumed) {
        EmitProgress(key, url, state, bytes_received, total_bytes, file_path,
                     error_message, speed_bps, active_threads, completed_chunks,
                     total_chunks, is_chunked, is_resumed);
      });
  EnsureIoWorkers(4);
}

XueHuaNaviteCacheManagerPlugin::~XueHuaNaviteCacheManagerPlugin() {
  if (registrar_ != nullptr) {
    CacheHostApi::SetUp(registrar_->messenger(), nullptr);
  }
  if (auto dispatch = CopyEventState()) {
    std::lock_guard<std::mutex> lock(dispatch->mu);
    dispatch->alive = false;
    dispatch->flutter_api.reset();
  }

  {
    std::lock_guard<std::mutex> lock(io_pool_mutex_);
    io_pool_stopping_ = true;
  }
  io_pool_cv_.notify_all();
  for (auto& worker : io_workers_) {
    if (worker.joinable()) worker.join();
  }

  download_engine_.reset();
  storage_.reset();

  StopPlatformDispatcher();
}

std::shared_ptr<XueHuaNaviteCacheManagerPlugin::EventDispatchState>
XueHuaNaviteCacheManagerPlugin::CopyEventState() const {
  std::lock_guard<std::mutex> lock(event_state_mu_);
  return event_state_;
}

void XueHuaNaviteCacheManagerPlugin::StartPlatformDispatcher() {
  HINSTANCE instance = GetModuleHandleW(nullptr);
  const wchar_t* class_name = L"XueHuaNaviteCacheManager.PlatformThread";
  WNDCLASSW existing = {};
  if (!GetClassInfoW(instance, class_name, &existing)) {
    WNDCLASSW window_class = {};
    window_class.lpfnWndProc = PlatformThreadWndProc;
    window_class.hInstance = instance;
    window_class.lpszClassName = class_name;
    RegisterClassW(&window_class);
  }
  platform_hwnd_ = CreateWindowExW(0, class_name, L"", 0, 0, 0, 0, 0,
                                   HWND_MESSAGE, nullptr, instance, nullptr);
}

void XueHuaNaviteCacheManagerPlugin::StopPlatformDispatcher() {
  HWND hwnd = static_cast<HWND>(platform_hwnd_);
  if (!hwnd) return;
  MSG msg;
  while (PeekMessageW(&msg, hwnd, kPlatformTaskMessage, kPlatformTaskMessage,
                      PM_REMOVE)) {
    std::unique_ptr<std::function<void()>> task(
        reinterpret_cast<std::function<void()>*>(msg.lParam));
  }
  DestroyWindow(hwnd);
  platform_hwnd_ = nullptr;
}

void XueHuaNaviteCacheManagerPlugin::PostToPlatformThread(
    std::function<void()> task) {
  if (!task) return;
  if (registrar_ != nullptr && PostWithRegistrar(registrar_, task, 0)) return;
  HWND hwnd = static_cast<HWND>(platform_hwnd_);
  if (!hwnd) return;
  auto* heap_task = new std::function<void()>(std::move(task));
  if (!PostMessageW(hwnd, kPlatformTaskMessage, 0,
                    reinterpret_cast<LPARAM>(heap_task))) {
    delete heap_task;
  }
}

void XueHuaNaviteCacheManagerPlugin::EnsureIoWorkers(int workers) {
  if (workers < 1) workers = 1;
  std::lock_guard<std::mutex> lock(io_pool_mutex_);
  while (static_cast<int>(io_workers_.size()) < workers) {
    io_workers_.emplace_back([this]() { IoWorkerLoop(); });
  }
}

void XueHuaNaviteCacheManagerPlugin::IoWorkerLoop() {
  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool com_ready = SUCCEEDED(com_hr);
  for (;;) {
    std::function<void()> job;
    {
      std::unique_lock<std::mutex> lock(io_pool_mutex_);
      io_pool_cv_.wait(lock, [this]() {
        return io_pool_stopping_ || !io_jobs_.empty();
      });
      if (io_jobs_.empty()) break;
      job = std::move(io_jobs_.front());
      io_jobs_.pop();
    }
    try {
      job();
    } catch (...) {
    }
  }
  if (com_ready) CoUninitialize();
}

void XueHuaNaviteCacheManagerPlugin::PostIoJob(std::function<void()> job) {
  if (!job) return;
  {
    std::lock_guard<std::mutex> lock(io_pool_mutex_);
    if (io_pool_stopping_) return;
    io_jobs_.push(std::move(job));
  }
  io_pool_cv_.notify_one();
}

void XueHuaNaviteCacheManagerPlugin::EmitProgress(
    const std::string& key,
    const std::string& url,
    WireCacheTransferState state,
    int64_t bytes_received,
    int64_t total_bytes,
    const std::string& file_path,
    const std::string& error_message,
    int64_t speed_bytes_per_second,
    int64_t active_threads,
    int64_t completed_chunks,
    int64_t total_chunks,
    bool is_chunked,
    bool is_resumed) {
  WireCacheProgressEvent event(
      key, url, state, bytes_received, total_bytes,
      file_path.empty() ? nullptr : &file_path,
      error_message.empty() ? nullptr : &error_message,
      speed_bytes_per_second, active_threads, completed_chunks, total_chunks,
      is_chunked, is_resumed);
  auto dispatch = CopyEventState();
  PostToPlatformThread([dispatch, event = std::move(event)]() {
    if (!dispatch) return;
    std::shared_ptr<CacheProgressFlutterApi> api;
    {
      std::lock_guard<std::mutex> lock(dispatch->mu);
      if (!dispatch->alive || !dispatch->flutter_api) return;
      api = dispatch->flutter_api;
    }
    api->OnProgress(event, []() {}, [](const FlutterError&) {});
  });
}

// MARK: - CacheHostApi

void XueHuaNaviteCacheManagerPlugin::Configure(
    const WireCacheManagerConfig& config,
    std::function<void(std::optional<FlutterError> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(std::optional<FlutterError>)>>(
          std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, config, shared_reply, dispatch]() {
    int new_conc = 4;
    int new_conns = 12;
    storage_->ApplyConfig(config, &new_conc, &new_conns);
    download_engine_->UpdateConcurrencyLimits(new_conc, new_conns);

    PostToPlatformThread([dispatch, shared_reply]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(std::nullopt);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::DownloadFile(
    const WireCacheRequest& request,
    std::function<void(ErrorOr<WireCacheFetchResult> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<WireCacheFetchResult>)>>(
          std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, request, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    download_engine_->ScheduleDownload(
        request,
        [this, shared_reply, dispatch](const DownloadOutcome& outcome) {
          PostToPlatformThread([dispatch, shared_reply, outcome]() {
            if (!dispatch) return;
            {
              std::lock_guard<std::mutex> lock(dispatch->mu);
              if (!dispatch->alive) return;
            }
            if (outcome.ok && outcome.result.has_value()) {
              (*shared_reply)(*outcome.result);
            } else {
              (*shared_reply)(
                  FlutterError(outcome.error_code, outcome.error_msg));
            }
          });
        });
  });
}

void XueHuaNaviteCacheManagerPlugin::PrefetchAll(
    const ::flutter::EncodableList& requests,
    std::function<void(ErrorOr<::flutter::EncodableList> reply)> result) {
  std::vector<WireCacheRequest> parsed = UnpackPrefetchRequests(requests);
  if (parsed.empty()) {
    result(::flutter::EncodableList());
    return;
  }

  auto shared_reply = std::make_shared<
      std::function<void(ErrorOr<::flutter::EncodableList>)>>(
      std::move(result));
  auto dispatch = CopyEventState();

  PostIoJob([this, parsed = std::move(parsed), shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    struct PrefetchState {
      std::mutex mu;
      size_t remaining = 0;
      std::vector<std::optional<WireCacheEntry>> slots;
    };
    auto prefetch_state = std::make_shared<PrefetchState>();
    prefetch_state->remaining = parsed.size();
    prefetch_state->slots.resize(parsed.size());

    for (size_t index = 0; index < parsed.size(); ++index) {
      download_engine_->ScheduleDownload(
          parsed[index], [this, shared_reply, dispatch, prefetch_state,
                          index](const DownloadOutcome& outcome) {
            ::flutter::EncodableList list_out;
            bool done = false;
            {
              std::lock_guard<std::mutex> lock(prefetch_state->mu);
              if (outcome.ok && outcome.result.has_value() &&
                  outcome.result->entry() != nullptr) {
                prefetch_state->slots[index] = *outcome.result->entry();
              }
              prefetch_state->remaining -= 1;
              if (prefetch_state->remaining == 0) {
                done = true;
                for (const auto& slot : prefetch_state->slots) {
                  if (slot.has_value()) {
                    list_out.push_back(::flutter::CustomEncodableValue(*slot));
                  }
                }
              }
            }
            if (done) {
              PostToPlatformThread(
                  [dispatch, shared_reply, list_out = std::move(list_out)]() {
                    if (!dispatch) return;
                    {
                      std::lock_guard<std::mutex> lock(dispatch->mu);
                      if (!dispatch->alive) return;
                    }
                    (*shared_reply)(list_out);
                  });
            }
          });
    }
  });
}

ErrorOr<bool> XueHuaNaviteCacheManagerPlugin::CancelDownload(
    const std::string& key_or_url,
    bool delete_partial) {
  return download_engine_->CancelDownload(
      key_or_url, delete_partial,
      [this](std::function<void()> job) { PostIoJob(std::move(job)); });
}

ErrorOr<bool> XueHuaNaviteCacheManagerPlugin::PauseDownload(
    const std::string& key_or_url) {
  return download_engine_->PauseDownload(key_or_url);
}

void XueHuaNaviteCacheManagerPlugin::ListIncompleteDownloads(
    std::function<void(ErrorOr<::flutter::EncodableList> reply)> result) {
  auto shared_reply = std::make_shared<
      std::function<void(ErrorOr<::flutter::EncodableList>)>>(
      std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, shared_reply, dispatch]() {
    auto metas = storage_->ListIncompleteDownloads();
    ::flutter::EncodableList out;
    out.reserve(metas.size());
    for (const auto& m : metas) {
      out.push_back(::flutter::CustomEncodableValue(m.ToWire()));
    }
    PostToPlatformThread([dispatch, shared_reply, out = std::move(out)]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(out);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::ClearIncompleteDownloads(
    std::function<void(ErrorOr<int64_t> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<int64_t>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, shared_reply, dispatch]() {
    const int64_t removed = storage_->ClearIncompleteDownloads();
    PostToPlatformThread([dispatch, shared_reply, removed]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(removed);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::GetFileFromCache(
    const std::string& key_or_url,
    bool ignore_expired,
    std::function<void(ErrorOr<std::optional<WireCacheEntry>> reply)> result) {
  auto shared_reply = std::make_shared<
      std::function<void(ErrorOr<std::optional<WireCacheEntry>>)>>(
      std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, key_or_url, ignore_expired, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const std::string key = storage_->ResolveKey(key_or_url);
    auto out_entry = storage_->GetFileFromCache(key, ignore_expired);
    if (out_entry.has_value()) {
      EmitProgress(out_entry->key(), out_entry->url(),
                   WireCacheTransferState::kCacheHit, out_entry->size_bytes(),
                   out_entry->size_bytes(), out_entry->file_path(), "", 0, 0, 1,
                   1, false, false);
    }
    PostToPlatformThread([dispatch, shared_reply, out_entry]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(out_entry);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::ReadCacheBytes(
    const std::string& key_or_url,
    bool ignore_expired,
    std::function<void(ErrorOr<std::optional<std::vector<uint8_t>>> reply)>
        result) {
  auto shared_reply = std::make_shared<
      std::function<void(ErrorOr<std::optional<std::vector<uint8_t>>>)>>(
      std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, key_or_url, ignore_expired, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const std::string key = storage_->ResolveKey(key_or_url);
    const std::string file_path =
        storage_->GetReadableFilePath(key, ignore_expired);

    std::optional<std::vector<uint8_t>> bytes_out;
    if (!file_path.empty()) {
      std::ifstream ifs(fs::path(Utf8ToWide(file_path)),
                        std::ios::binary | std::ios::ate);
      if (ifs.is_open()) {
        const std::streamsize size = ifs.tellg();
        if (size >= 0) {
          ifs.seekg(0, std::ios::beg);
          std::vector<uint8_t> bytes(static_cast<size_t>(size));
          if (size == 0 ||
              ifs.read(reinterpret_cast<char*>(bytes.data()), size)) {
            bytes_out = std::move(bytes);
          }
        }
      }
    }
    PostToPlatformThread(
        [dispatch, shared_reply, bytes_out = std::move(bytes_out)]() {
          if (!dispatch) return;
          {
            std::lock_guard<std::mutex> lock(dispatch->mu);
            if (!dispatch->alive) return;
          }
          (*shared_reply)(bytes_out);
        });
  });
}

void XueHuaNaviteCacheManagerPlugin::ContainsKey(
    const std::string& key_or_url,
    bool ignore_expired,
    std::function<void(ErrorOr<bool> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<bool>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, key_or_url, ignore_expired, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const bool exists =
        storage_->ContainsKey(storage_->ResolveKey(key_or_url), ignore_expired);
    PostToPlatformThread([dispatch, shared_reply, exists]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(exists);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::PutBytes(
    const std::string& key,
    const std::vector<uint8_t>& bytes,
    const std::string* url,
    const std::string* file_extension,
    const std::string* mime_type,
    const std::string* tag,
    const int64_t* ttl_seconds,
    bool pinned,
    std::function<void(ErrorOr<WireCacheEntry> reply)> result) {
  const std::string clean_key = TrimAscii(key);
  if (clean_key.empty()) {
    result(FlutterError("INVALID_ARGS", "key and bytes are required"));
    return;
  }

  const std::string url_str = url ? *url : ("local://" + clean_key);
  const std::string ext_str = file_extension ? *file_extension : "";
  const std::string mime_str =
      (mime_type && !mime_type->empty()) ? *mime_type
                                         : "application/octet-stream";
  const std::string tag_str = tag ? *tag : "";
  const std::optional<int64_t> ttl_opt =
      ttl_seconds ? std::optional<int64_t>(*ttl_seconds) : std::nullopt;

  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<WireCacheEntry>)>>(
          std::move(result));
  auto dispatch = CopyEventState();

  PostIoJob([this, clean_key, bytes, url_str, ext_str, mime_str, tag_str,
             ttl_opt, pinned, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const CacheConfig cfg = storage_->GetConfig();

    const std::string ext = InferExtension(url_str, mime_str, ext_str);
    const std::string stem = SafeFileStem(clean_key);
    const fs::path root_dir_fs(Utf8ToWide(storage_->GetCacheRootDir(true)));
    const fs::path dest_path = root_dir_fs / Utf8ToWide(stem + "." + ext);
    const fs::path tmp_path =
        root_dir_fs / Utf8ToWide(stem + "." + UniqueTempSuffix() + ".put.tmp");

    bool wrote_ok = false;
    {
      std::ofstream ofs(tmp_path, std::ios::binary | std::ios::trunc);
      if (ofs.is_open()) {
        if (!bytes.empty()) {
          ofs.write(reinterpret_cast<const char*>(bytes.data()),
                    static_cast<std::streamsize>(bytes.size()));
        }
        ofs.flush();
        ofs.close();
        wrote_ok = static_cast<bool>(ofs);
      }
    }
    if (!wrote_ok ||
        !MoveFileExW(tmp_path.wstring().c_str(), dest_path.wstring().c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
      DeleteFileW(tmp_path.wstring().c_str());
      PostToPlatformThread([dispatch, shared_reply]() {
        if (!dispatch) return;
        {
          std::lock_guard<std::mutex> lock(dispatch->mu);
          if (!dispatch->alive) return;
        }
        (*shared_reply)(
            FlutterError("PUT_BYTES_FAILED", "Failed writing cache file"));
      });
      return;
    }

    const int64_t now = CurrentTimeMs();
    const int64_t ttl_sec = ttl_opt ? *ttl_opt : cfg.default_ttl_seconds;
    CacheRecord rec;
    rec.key = clean_key;
    rec.url = url_str;
    rec.file_path = WideToUtf8(dest_path.wstring());
    rec.size_bytes = static_cast<int64_t>(bytes.size());
    rec.created_at_ms = now;
    rec.last_accessed_at_ms = now;
    rec.expires_at_ms = now + ttl_sec * 1000LL;
    rec.hit_count = 1;
    rec.tag = tag_str;
    rec.mime_type = mime_str;
    rec.checksum = ComputeBCryptHash(bytes.data(), bytes.size(), "sha256");
    rec.checksum_algorithm = "sha256";
    rec.pinned = pinned;

    WireCacheEntry wire_entry = storage_->PutRecord(rec, cfg.auto_trim_on_write);
    PostToPlatformThread([dispatch, shared_reply, wire_entry]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(wire_entry);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::PutFile(
    const std::string& key,
    const std::string& source_file_path,
    const std::string* url,
    const std::string* file_extension,
    const std::string* mime_type,
    const std::string* tag,
    const int64_t* ttl_seconds,
    bool pinned,
    std::function<void(ErrorOr<WireCacheEntry> reply)> result) {
  const std::string clean_key = TrimAscii(key);
  const std::string clean_source = TrimAscii(source_file_path);
  if (clean_key.empty() || clean_source.empty()) {
    result(FlutterError("INVALID_SOURCE", "Source file does not exist"));
    return;
  }

  const std::string url_str = url ? *url : ("file://" + clean_source);
  const std::string source_ext =
      WideToUtf8(fs::path(Utf8ToWide(clean_source)).extension().wstring());
  const std::string ext_str =
      (file_extension && !file_extension->empty()) ? *file_extension
                                                   : source_ext;
  const std::string mime_str =
      (mime_type && !mime_type->empty()) ? *mime_type
                                         : "application/octet-stream";
  const std::string tag_str = tag ? *tag : "";
  const std::optional<int64_t> ttl_opt =
      ttl_seconds ? std::optional<int64_t>(*ttl_seconds) : std::nullopt;

  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<WireCacheEntry>)>>(
          std::move(result));
  auto dispatch = CopyEventState();

  PostIoJob([this, clean_key, clean_source, url_str, ext_str, mime_str, tag_str,
             ttl_opt, pinned, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();

    std::error_code ec;
    const fs::path src_fs_path(Utf8ToWide(clean_source));
    if (!fs::exists(src_fs_path, ec) || !fs::is_regular_file(src_fs_path, ec)) {
      PostToPlatformThread([dispatch, shared_reply]() {
        if (!dispatch) return;
        {
          std::lock_guard<std::mutex> lock(dispatch->mu);
          if (!dispatch->alive) return;
        }
        (*shared_reply)(
            FlutterError("INVALID_SOURCE", "Source file does not exist"));
      });
      return;
    }

    const CacheConfig cfg = storage_->GetConfig();
    const std::string ext = InferExtension(url_str, mime_str, ext_str);
    const std::string stem = SafeFileStem(clean_key);
    const fs::path root_dir_fs(Utf8ToWide(storage_->GetCacheRootDir(true)));
    const fs::path dest_path = root_dir_fs / Utf8ToWide(stem + "." + ext);
    std::error_code eq_ec;
    const bool same_file =
        fs::exists(dest_path, eq_ec) &&
        fs::equivalent(src_fs_path, dest_path, eq_ec) && !eq_ec;
    if (!same_file) {
      const fs::path tmp_path =
          root_dir_fs / Utf8ToWide(stem + "." + UniqueTempSuffix() + ".put.tmp");
      fs::copy_file(src_fs_path, tmp_path, fs::copy_options::overwrite_existing,
                    ec);
      if (ec ||
          !MoveFileExW(tmp_path.wstring().c_str(), dest_path.wstring().c_str(),
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        DeleteFileW(tmp_path.wstring().c_str());
        PostToPlatformThread([dispatch, shared_reply]() {
          if (!dispatch) return;
          {
            std::lock_guard<std::mutex> lock(dispatch->mu);
            if (!dispatch->alive) return;
          }
          (*shared_reply)(
              FlutterError("PUT_FILE_FAILED", "Failed copying source file"));
        });
        return;
      }
    }

    const int64_t file_sz = static_cast<int64_t>(fs::file_size(dest_path, ec));
    const int64_t now = CurrentTimeMs();
    const int64_t ttl_sec = ttl_opt ? *ttl_opt : cfg.default_ttl_seconds;
    CacheRecord rec;
    rec.key = clean_key;
    rec.url = url_str;
    rec.file_path = WideToUtf8(dest_path.wstring());
    rec.size_bytes = file_sz;
    rec.created_at_ms = now;
    rec.last_accessed_at_ms = now;
    rec.expires_at_ms = now + ttl_sec * 1000LL;
    rec.hit_count = 1;
    rec.tag = tag_str;
    rec.mime_type = mime_str;
    rec.checksum = ComputeBCryptFileHash(dest_path, "sha256");
    rec.checksum_algorithm = "sha256";
    rec.pinned = pinned;

    WireCacheEntry wire_entry = storage_->PutRecord(rec, cfg.auto_trim_on_write);
    PostToPlatformThread([dispatch, shared_reply, wire_entry]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(wire_entry);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::SetPinned(
    const std::string& key_or_url,
    bool pinned,
    std::function<void(ErrorOr<bool> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<bool>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, key_or_url, pinned, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const bool updated =
        storage_->SetPinned(storage_->ResolveKey(key_or_url), pinned);
    PostToPlatformThread([dispatch, shared_reply, updated]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(updated);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::RemoveFile(
    const std::string& key_or_url,
    std::function<void(ErrorOr<bool> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<bool>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, key_or_url, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const bool removed =
        storage_->RemoveFile(storage_->ResolveKey(key_or_url));
    PostToPlatformThread([dispatch, shared_reply, removed]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(removed);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::RemoveByTag(
    const std::string& tag,
    std::function<void(ErrorOr<int64_t> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<int64_t>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, tag, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const int64_t removed_count = storage_->RemoveByTag(tag);
    PostToPlatformThread([dispatch, shared_reply, removed_count]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(removed_count);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::RemoveExpired(
    std::function<void(ErrorOr<int64_t> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<int64_t>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const int64_t removed = storage_->RemoveExpired();
    PostToPlatformThread([dispatch, shared_reply, removed]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(removed);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::TrimToSize(
    int64_t max_bytes,
    std::function<void(ErrorOr<int64_t> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<int64_t>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, max_bytes, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const int64_t evicted = storage_->TrimToSize(max_bytes);
    PostToPlatformThread([dispatch, shared_reply, evicted]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(evicted);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::ClearAll(
    bool include_pinned,
    std::function<void(ErrorOr<int64_t> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<int64_t>)>>(std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, include_pinned, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    const int64_t cleared = storage_->ClearAll(include_pinned);
    PostToPlatformThread([dispatch, shared_reply, cleared]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(cleared);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::ListEntries(
    const std::string* tag,
    bool include_expired,
    std::function<void(ErrorOr<::flutter::EncodableList> reply)> result) {
  const std::optional<std::string> tag_opt =
      tag ? std::optional<std::string>(*tag) : std::nullopt;
  auto shared_reply = std::make_shared<
      std::function<void(ErrorOr<::flutter::EncodableList>)>>(
      std::move(result));
  auto dispatch = CopyEventState();

  PostIoJob([this, tag_opt, include_expired, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    auto filtered = storage_->ListEntries(tag_opt, include_expired);
    ::flutter::EncodableList out;
    out.reserve(filtered.size());
    for (const auto& rec : filtered) {
      out.push_back(::flutter::CustomEncodableValue(rec.ToWireEntry()));
    }
    PostToPlatformThread([dispatch, shared_reply, out = std::move(out)]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(out);
    });
  });
}

void XueHuaNaviteCacheManagerPlugin::GetStats(
    std::function<void(ErrorOr<WireCacheStats> reply)> result) {
  auto shared_reply =
      std::make_shared<std::function<void(ErrorOr<WireCacheStats>)>>(
          std::move(result));
  auto dispatch = CopyEventState();
  PostIoJob([this, shared_reply, dispatch]() {
    storage_->EnsureIndexLoaded();
    WireCacheStats stats = storage_->GetStats();
    PostToPlatformThread([dispatch, shared_reply, stats = std::move(stats)]() {
      if (!dispatch) return;
      {
        std::lock_guard<std::mutex> lock(dispatch->mu);
        if (!dispatch->alive) return;
      }
      (*shared_reply)(stats);
    });
  });
}

ErrorOr<WireCachePlatformCapabilities>
XueHuaNaviteCacheManagerPlugin::GetCapabilities() {
  return WireCachePlatformCapabilities(
      "windows", true, true, true, false,
      "LOCALAPPDATA/Temp + WinHTTP Chunked Engine + Streaming BCrypt",
      storage_->GetCacheRootDir(false), true, true);
}

}  // namespace xue_hua_navite_cache_manager
