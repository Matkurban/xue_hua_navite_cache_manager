#include "include/xue_hua_navite_cache_manager/xue_hua_navite_cache_manager_plugin.h"

#include <flutter_linux/flutter_linux.h>
#include <glib.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "messages.g.h"
#include "src/cache_storage_index.h"
#include "src/cache_types.h"
#include "src/cache_utils.h"
#include "src/chunked_download_engine.h"
#include "xue_hua_navite_cache_manager_plugin_private.h"

#define XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(obj) \
  (G_TYPE_CHECK_INSTANCE_CAST(                   \
      (obj), xue_hua_navite_cache_manager_plugin_get_type(), \
      XueHuaNaviteCacheManagerPlugin))

struct _XueHuaNaviteCacheManagerPlugin {
  GObject parent_instance;
  FlBinaryMessenger* messenger;
  XueHuaCacheCacheProgressFlutterApi* flutter_api;
  std::atomic<bool> disposed;
};

G_DEFINE_TYPE(XueHuaNaviteCacheManagerPlugin,
              xue_hua_navite_cache_manager_plugin,
              g_object_get_type())

namespace {

using namespace xue_hua_cache;

struct ProgressPayload {
  XueHuaNaviteCacheManagerPlugin* self = nullptr;
  std::string key;
  std::string url;
  XueHuaCacheWireCacheTransferState state =
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_STARTED;
  std::string file_path;
  std::string error;
  int64_t bytes = 0;
  int64_t total = 0;
  int64_t speed_bps = 0;
  int64_t active_threads = 0;
  int64_t completed_chunks = 0;
  int64_t total_chunks = 0;
  bool is_chunked = false;
  bool is_resumed = false;
};

static gboolean ProgressOnMain(gpointer data) {
  std::unique_ptr<ProgressPayload> payload(static_cast<ProgressPayload*>(data));
  XueHuaNaviteCacheManagerPlugin* self = payload->self;
  if (self && !self->disposed.load(std::memory_order_acquire) &&
      self->flutter_api) {
    g_autoptr(XueHuaCacheWireCacheProgressEvent) event =
        xue_hua_cache_wire_cache_progress_event_new(
            payload->key.c_str(), payload->url.c_str(), payload->state,
            payload->bytes, payload->total,
            payload->file_path.empty() ? nullptr : payload->file_path.c_str(),
            payload->error.empty() ? nullptr : payload->error.c_str(),
            payload->speed_bps, payload->active_threads,
            payload->completed_chunks, payload->total_chunks,
            payload->is_chunked ? TRUE : FALSE,
            payload->is_resumed ? TRUE : FALSE);
    xue_hua_cache_cache_progress_flutter_api_on_progress(
        self->flutter_api, event, nullptr, nullptr, nullptr);
  }
  g_object_unref(self);
  return G_SOURCE_REMOVE;
}

void PostProgress(XueHuaNaviteCacheManagerPlugin* self,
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
  if (!self || self->disposed.load(std::memory_order_acquire)) return;
  auto* payload = new ProgressPayload();
  payload->self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(g_object_ref(self));
  payload->key = key;
  payload->url = url;
  payload->state = state;
  payload->bytes = bytes;
  payload->total = total;
  payload->file_path = file_path;
  payload->error = error;
  payload->speed_bps = speed_bps;
  payload->active_threads = active_threads;
  payload->completed_chunks = completed_chunks;
  payload->total_chunks = total_chunks;
  payload->is_chunked = is_chunked;
  payload->is_resumed = is_resumed;
  g_idle_add(ProgressOnMain, payload);
}

ProgressEmitter MakeProgressEmitter(XueHuaNaviteCacheManagerPlugin* self) {
  auto plugin_holder = std::shared_ptr<XueHuaNaviteCacheManagerPlugin>(
      XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(g_object_ref(self)),
      [](XueHuaNaviteCacheManagerPlugin* ptr) {
        if (ptr) g_object_unref(ptr);
      });
  return [plugin_holder](const std::string& key, const std::string& url,
                         XueHuaCacheWireCacheTransferState state, int64_t bytes,
                         int64_t total, const std::string& file_path,
                         const std::string& error, int64_t speed_bps,
                         int64_t active_threads, int64_t completed_chunks,
                         int64_t total_chunks, bool is_chunked,
                         bool is_resumed) {
    PostProgress(plugin_holder.get(), key, url, state, bytes, total, file_path,
                 error, speed_bps, active_threads, completed_chunks,
                 total_chunks, is_chunked, is_resumed);
  };
}

struct MainCallbackTask {
  XueHuaNaviteCacheManagerPlugin* self = nullptr;
  XueHuaCacheCacheHostApiResponseHandle* handle = nullptr;
  std::function<void()> callback;
};

static gboolean RunMainCallback(gpointer data) {
  std::unique_ptr<MainCallbackTask> task(static_cast<MainCallbackTask*>(data));
  if (task->self && !task->self->disposed.load(std::memory_order_acquire) &&
      task->callback) {
    task->callback();
  }
  if (task->handle) {
    g_object_unref(task->handle);
  }
  if (task->self) {
    g_object_unref(task->self);
  }
  return G_SOURCE_REMOVE;
}

void PostMainResponse(XueHuaNaviteCacheManagerPlugin* self,
                      XueHuaCacheCacheHostApiResponseHandle* handle,
                      std::function<void()> fn) {
  if (!self || self->disposed.load(std::memory_order_acquire)) return;
  auto* task = new MainCallbackTask();
  task->self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(g_object_ref(self));
  task->handle =
      handle
          ? XUE_HUA_CACHE_CACHE_HOST_API_RESPONSE_HANDLE(g_object_ref(handle))
          : nullptr;
  task->callback = std::move(fn);
  g_idle_add(RunMainCallback, task);
}

// MARK: - Pigeon CacheHostApi VTable Handlers

void HandleConfigure(XueHuaCacheWireCacheManagerConfig* config,
                     XueHuaCacheCacheHostApiResponseHandle* response_handle,
                     gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  if (!config) {
    xue_hua_cache_cache_host_api_respond_error_configure(
        response_handle, "INVALID_ARGS", "config is required", nullptr);
    return;
  }

  const int64_t next_max_bytes = std::max<int64_t>(
      1, xue_hua_cache_wire_cache_manager_config_get_max_disk_cache_bytes(
             config));
  const int next_max_entries = std::max(
      1, static_cast<int>(
             xue_hua_cache_wire_cache_manager_config_get_max_entries(config)));
  const int64_t next_default_ttl = std::max<int64_t>(
      0, xue_hua_cache_wire_cache_manager_config_get_default_ttl_seconds(
             config));
  const std::string next_policy = EvictionPolicyToString(
      xue_hua_cache_wire_cache_manager_config_get_eviction_policy(config));
  const gchar* raw_subdir =
      xue_hua_cache_wire_cache_manager_config_get_cache_subdirectory(config);
  const std::string trimmed_subdir = TrimAscii(raw_subdir ? raw_subdir : "");
  const int next_conc = std::max(
      1,
      static_cast<int>(
          xue_hua_cache_wire_cache_manager_config_get_max_concurrent_downloads(
              config)));
  const int next_connect_ms = std::max(
      1,
      static_cast<int>(
          xue_hua_cache_wire_cache_manager_config_get_connect_timeout_ms(
              config)));
  const int next_read_ms = std::max(
      1, static_cast<int>(
             xue_hua_cache_wire_cache_manager_config_get_read_timeout_ms(
                 config)));
  const std::map<std::string, std::string> next_headers = ExtractFlStringMap(
      xue_hua_cache_wire_cache_manager_config_get_default_headers(config));
  const bool next_respect_http =
      xue_hua_cache_wire_cache_manager_config_get_respect_http_cache_headers(
          config) != FALSE;
  const bool next_auto_trim =
      xue_hua_cache_wire_cache_manager_config_get_auto_trim_on_write(config) !=
      FALSE;
  const bool next_enable_chunked =
      xue_hua_cache_wire_cache_manager_config_get_enable_chunked_download(
          config) != FALSE;
  const int next_chunk_threads = std::max(
      1,
      static_cast<int>(
          xue_hua_cache_wire_cache_manager_config_get_chunk_download_threads(
              config)));
  const int64_t next_min_chunked_bytes = std::max<int64_t>(
      1, xue_hua_cache_wire_cache_manager_config_get_min_chunked_download_bytes(
             config));
  const int64_t next_chunk_size_bytes = std::max<int64_t>(
      kMinChunkBytes,
      xue_hua_cache_wire_cache_manager_config_get_chunk_size_bytes(config));
  const bool next_enable_resumable =
      xue_hua_cache_wire_cache_manager_config_get_enable_resumable_download(
          config) != FALSE;
  const int next_max_retries = std::max(
      0, static_cast<int>(
             xue_hua_cache_wire_cache_manager_config_get_max_chunk_retries(
                 config)));
  const int next_retry_delay_ms = std::max(
      0, static_cast<int>(
             xue_hua_cache_wire_cache_manager_config_get_chunk_retry_delay_ms(
                 config)));
  const int64_t next_incomplete_ttl = std::max<int64_t>(
      0,
      xue_hua_cache_wire_cache_manager_config_get_incomplete_download_ttl_seconds(
          config));
  const int next_max_total_conns = std::max(
      1,
      static_cast<int>(
          xue_hua_cache_wire_cache_manager_config_get_max_total_download_connections(
              config)));

  g_object_ref(self);
  g_object_ref(response_handle);
  const bool queued = GetIoPool().Post([self, response_handle, next_max_bytes,
                                        next_max_entries, next_default_ttl,
                                        next_policy, trimmed_subdir, next_conc,
                                        next_connect_ms, next_read_ms,
                                        next_headers, next_respect_http,
                                        next_auto_trim, next_enable_chunked,
                                        next_chunk_threads,
                                        next_min_chunked_bytes,
                                        next_chunk_size_bytes,
                                        next_enable_resumable, next_max_retries,
                                        next_retry_delay_ms,
                                        next_incomplete_ttl,
                                        next_max_total_conns]() {
    ApplyConfigUpdate(next_max_bytes, next_max_entries, next_default_ttl,
                      next_policy, trimmed_subdir, next_conc, next_connect_ms,
                      next_read_ms, next_headers, next_respect_http,
                      next_auto_trim, next_enable_chunked, next_chunk_threads,
                      next_min_chunked_bytes, next_chunk_size_bytes,
                      next_enable_resumable, next_max_retries,
                      next_retry_delay_ms, next_incomplete_ttl,
                      next_max_total_conns);
    CleanupExpiredPartialFiles(GetCacheRootDir(false), GetActiveDownloadKeys());

    PostMainResponse(self, response_handle, [response_handle]() {
      xue_hua_cache_cache_host_api_respond_configure(response_handle);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleDownloadFile(XueHuaCacheWireCacheRequest* request,
                        XueHuaCacheCacheHostApiResponseHandle* response_handle,
                        gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  DownloadRequest parsed = ParseDownloadRequest(request);
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, parsed]() {
    EnsureIndexLoaded();
    ScheduleDownload(parsed, MakeProgressEmitter(self),
                     [self, response_handle](const DownloadOutcome& outcome) {
                       PostMainResponse(
                           self, response_handle, [response_handle, outcome]() {
                             if (outcome.ok) {
                               g_autoptr(XueHuaCacheWireCacheFetchResult) res =
                                   OutcomeToWireResult(outcome);
                               xue_hua_cache_cache_host_api_respond_download_file(
                                   response_handle, res);
                             } else {
                               xue_hua_cache_cache_host_api_respond_error_download_file(
                                   response_handle, outcome.error_code.c_str(),
                                   outcome.error_message.c_str(), nullptr);
                             }
                           });
                     });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandlePrefetchAll(FlValue* requests,
                       XueHuaCacheCacheHostApiResponseHandle* response_handle,
                       gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  std::vector<DownloadRequest> parsed;
  if (requests && fl_value_get_type(requests) == FL_VALUE_TYPE_LIST) {
    const size_t len = fl_value_get_length(requests);
    parsed.reserve(len);
    for (size_t i = 0; i < len; ++i) {
      FlValue* item = fl_value_get_list_value(requests, i);
      if (item && fl_value_get_type(item) == FL_VALUE_TYPE_CUSTOM &&
          fl_value_get_custom_type(item) ==
              xue_hua_cache_wire_cache_request_type_id) {
        auto* wire_req = XUE_HUA_CACHE_WIRE_CACHE_REQUEST(
            fl_value_get_custom_value_object(item));
        parsed.push_back(ParseDownloadRequest(wire_req));
      }
    }
  }

  if (parsed.empty()) {
    g_autoptr(FlValue) empty = fl_value_new_list();
    xue_hua_cache_cache_host_api_respond_prefetch_all(response_handle, empty);
    return;
  }

  g_object_ref(self);
  g_object_ref(response_handle);
  const bool queued = GetIoPool().Post([self, response_handle,
                                        parsed = std::move(parsed)]() {
    EnsureIndexLoaded();
    struct PrefetchState {
      std::mutex mu;
      size_t remaining = 0;
      std::vector<DownloadOutcome> slots;
      bool posted = false;
    };
    auto prefetch_state = std::make_shared<PrefetchState>();
    prefetch_state->remaining = parsed.size();
    prefetch_state->slots.resize(parsed.size());
    const ProgressEmitter emitter = MakeProgressEmitter(self);

    for (size_t index = 0; index < parsed.size(); ++index) {
      ScheduleDownload(
          parsed[index], emitter,
          [self, response_handle, prefetch_state,
           index](const DownloadOutcome& outcome) {
            bool done = false;
            std::vector<DownloadOutcome> slots;
            {
              std::lock_guard<std::mutex> lock(prefetch_state->mu);
              prefetch_state->slots[index] = outcome;
              prefetch_state->remaining -= 1;
              if (prefetch_state->remaining == 0 && !prefetch_state->posted) {
                prefetch_state->posted = true;
                done = true;
                slots = std::move(prefetch_state->slots);
              }
            }
            if (done) {
              PostMainResponse(
                  self, response_handle,
                  [response_handle, slots = std::move(slots)]() {
                    g_autoptr(FlValue) list = fl_value_new_list();
                    for (const auto& item : slots) {
                      if (!item.ok) continue;
                      g_autoptr(XueHuaCacheWireCacheEntry) wire =
                          item.entry.ToWireEntry();
                      fl_value_append_take(
                          list, fl_value_new_custom_object(
                                    xue_hua_cache_wire_cache_entry_type_id,
                                    G_OBJECT(wire)));
                    }
                    xue_hua_cache_cache_host_api_respond_prefetch_all(
                        response_handle, list);
                  });
            }
          });
    }
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

XueHuaCacheCacheHostApiCancelDownloadResponse* HandleCancelDownload(
    const gchar* key_or_url,
    gboolean delete_partial,
    gpointer /*user_data*/) {
  return cancel_download_response(key_or_url, delete_partial);
}

XueHuaCacheCacheHostApiPauseDownloadResponse* HandlePauseDownload(
    const gchar* key_or_url,
    gpointer /*user_data*/) {
  return pause_download_response(key_or_url);
}

void HandleListIncompleteDownloads(
    XueHuaCacheCacheHostApiResponseHandle* response_handle,
    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle]() {
    std::vector<PartialCheckpoint> items = ListIncompleteDownloads(
        GetCacheRootDir(false), GetActiveDownloadKeys());

    PostMainResponse(
        self, response_handle,
        [response_handle, items = std::move(items)]() {
          g_autoptr(FlValue) list = fl_value_new_list();
          for (const auto& cp : items) {
            g_autoptr(XueHuaCacheWireCacheIncompleteDownload) wire =
                xue_hua_cache_wire_cache_incomplete_download_new(
                    cp.key.c_str(), cp.url.c_str(), cp.total_bytes,
                    cp.DownloadedBytes(),
                    static_cast<int64_t>(cp.chunks.size()),
                    cp.CompletedChunks(),
                    cp.etag.empty() ? nullptr : cp.etag.c_str(),
                    cp.last_modified.empty() ? nullptr
                                             : cp.last_modified.c_str(),
                    cp.updated_at_ms, cp.expires_at_ms);
            fl_value_append_take(
                list,
                fl_value_new_custom_object(
                    xue_hua_cache_wire_cache_incomplete_download_type_id,
                    G_OBJECT(wire)));
          }
          xue_hua_cache_cache_host_api_respond_list_incomplete_downloads(
              response_handle, list);
        });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleClearIncompleteDownloads(
    XueHuaCacheCacheHostApiResponseHandle* response_handle,
    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle]() {
    const int64_t cleared = ClearIncompleteDownloads(GetCacheRootDir(false),
                                                     GetActiveDownloadKeys());
    PostMainResponse(self, response_handle, [response_handle, cleared]() {
      xue_hua_cache_cache_host_api_respond_clear_incomplete_downloads(
          response_handle, cleared);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleGetFileFromCache(
    const gchar* key_or_url,
    gboolean ignore_expired,
    XueHuaCacheCacheHostApiResponseHandle* response_handle,
    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string target = key_or_url ? key_or_url : "";
  const bool check_expired = ignore_expired != FALSE;
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, target,
                                        check_expired]() {
    const std::optional<LinuxCacheRecord> found =
        GetEntry(target, check_expired);
    if (found.has_value()) {
      PostProgress(
          self, found->key, found->url,
          XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_TRANSFER_STATE_CACHE_HIT,
          found->size_bytes, found->size_bytes, found->file_path);
    }
    PostMainResponse(self, response_handle, [response_handle, found]() {
      if (found.has_value()) {
        g_autoptr(XueHuaCacheWireCacheEntry) wire = found->ToWireEntry();
        xue_hua_cache_cache_host_api_respond_get_file_from_cache(
            response_handle, wire);
      } else {
        xue_hua_cache_cache_host_api_respond_get_file_from_cache(
            response_handle, nullptr);
      }
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleReadCacheBytes(
    const gchar* key_or_url,
    gboolean ignore_expired,
    XueHuaCacheCacheHostApiResponseHandle* response_handle,
    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string target = key_or_url ? key_or_url : "";
  const bool check_expired = ignore_expired != FALSE;
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, target,
                                        check_expired]() {
    auto bytes_out = ReadEntryBytes(target, check_expired);
    PostMainResponse(
        self, response_handle,
        [response_handle, bytes_out = std::move(bytes_out)]() {
          if (bytes_out.has_value()) {
            const uint8_t empty_byte = 0;
            const uint8_t* ptr =
                bytes_out->empty() ? &empty_byte : bytes_out->data();
            xue_hua_cache_cache_host_api_respond_read_cache_bytes(
                response_handle, ptr, bytes_out->size());
          } else {
            xue_hua_cache_cache_host_api_respond_read_cache_bytes(
                response_handle, nullptr, 0);
          }
        });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleContainsKey(const gchar* key_or_url,
                       gboolean ignore_expired,
                       XueHuaCacheCacheHostApiResponseHandle* response_handle,
                       gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string target = key_or_url ? key_or_url : "";
  const bool check_expired = ignore_expired != FALSE;
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, target,
                                        check_expired]() {
    const bool exists = ContainsEntry(target, check_expired);
    PostMainResponse(self, response_handle, [response_handle, exists]() {
      xue_hua_cache_cache_host_api_respond_contains_key(
          response_handle, exists ? TRUE : FALSE);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandlePutBytes(const gchar* key,
                    const uint8_t* bytes,
                    size_t bytes_length,
                    const gchar* url,
                    const gchar* file_extension,
                    const gchar* mime_type,
                    const gchar* tag,
                    int64_t* ttl_seconds,
                    gboolean pinned,
                    XueHuaCacheCacheHostApiResponseHandle* response_handle,
                    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string clean_key = TrimAscii(key ? key : "");
  if (clean_key.empty()) {
    xue_hua_cache_cache_host_api_respond_error_put_bytes(
        response_handle, "INVALID_ARGS", "key and bytes are required", nullptr);
    return;
  }

  std::vector<uint8_t> bytes_copy;
  if (bytes_length > 0 && bytes != nullptr) {
    bytes_copy.assign(bytes, bytes + bytes_length);
  }
  const std::string url_str = url ? url : ("local://" + clean_key);
  const std::string ext_str = file_extension ? file_extension : "";
  const std::string mime_str =
      (mime_type && mime_type[0] != '\0') ? mime_type
                                          : "application/octet-stream";
  const std::string tag_str = tag ? tag : "";
  const std::optional<int64_t> ttl_opt =
      ttl_seconds ? std::optional<int64_t>(*ttl_seconds) : std::nullopt;
  const bool is_pinned = pinned != FALSE;

  g_object_ref(self);
  g_object_ref(response_handle);
  const bool queued = GetIoPool().Post([self, response_handle, clean_key,
                                        bytes_copy = std::move(bytes_copy),
                                        url_str, ext_str, mime_str, tag_str,
                                        ttl_opt, is_pinned]() {
    const PutOperationResult res =
        PutBytesToCache(clean_key, bytes_copy, url_str, ext_str, mime_str,
                        tag_str, ttl_opt, is_pinned);
    PostMainResponse(self, response_handle, [response_handle, res]() {
      if (res.ok) {
        g_autoptr(XueHuaCacheWireCacheEntry) wire = res.entry.ToWireEntry();
        xue_hua_cache_cache_host_api_respond_put_bytes(response_handle, wire);
      } else {
        xue_hua_cache_cache_host_api_respond_error_put_bytes(
            response_handle, res.error_code.c_str(), res.error_message.c_str(),
            nullptr);
      }
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandlePutFile(const gchar* key,
                   const gchar* source_file_path,
                   const gchar* url,
                   const gchar* file_extension,
                   const gchar* mime_type,
                   const gchar* tag,
                   int64_t* ttl_seconds,
                   gboolean pinned,
                   XueHuaCacheCacheHostApiResponseHandle* response_handle,
                   gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string clean_key = TrimAscii(key ? key : "");
  const std::string clean_source =
      TrimAscii(source_file_path ? source_file_path : "");
  if (clean_key.empty() || clean_source.empty()) {
    xue_hua_cache_cache_host_api_respond_error_put_file(
        response_handle, "INVALID_SOURCE", "Source file does not exist",
        nullptr);
    return;
  }

  const std::string url_str = url ? url : ("file://" + clean_source);
  std::string ext_str = file_extension ? file_extension : "";
  if (ext_str.empty()) {
    const auto slash = clean_source.find_last_of('/');
    const std::string fname = (slash == std::string::npos)
                                  ? clean_source
                                  : clean_source.substr(slash + 1);
    const auto dot = fname.find_last_of('.');
    if (dot != std::string::npos && dot + 1 < fname.size()) {
      ext_str = fname.substr(dot + 1);
    }
  }
  const std::string mime_str =
      (mime_type && mime_type[0] != '\0') ? mime_type
                                          : "application/octet-stream";
  const std::string tag_str = tag ? tag : "";
  const std::optional<int64_t> ttl_opt =
      ttl_seconds ? std::optional<int64_t>(*ttl_seconds) : std::nullopt;
  const bool is_pinned = pinned != FALSE;

  g_object_ref(self);
  g_object_ref(response_handle);
  const bool queued = GetIoPool().Post([self, response_handle, clean_key,
                                        clean_source, url_str, ext_str,
                                        mime_str, tag_str, ttl_opt,
                                        is_pinned]() {
    const PutOperationResult res =
        PutFileToCache(clean_key, clean_source, url_str, ext_str, mime_str,
                       tag_str, ttl_opt, is_pinned);
    PostMainResponse(self, response_handle, [response_handle, res]() {
      if (res.ok) {
        g_autoptr(XueHuaCacheWireCacheEntry) wire = res.entry.ToWireEntry();
        xue_hua_cache_cache_host_api_respond_put_file(response_handle, wire);
      } else {
        xue_hua_cache_cache_host_api_respond_error_put_file(
            response_handle, res.error_code.c_str(), res.error_message.c_str(),
            nullptr);
      }
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleSetPinned(const gchar* key_or_url,
                     gboolean pinned,
                     XueHuaCacheCacheHostApiResponseHandle* response_handle,
                     gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string target = key_or_url ? key_or_url : "";
  const bool next_pinned = pinned != FALSE;
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, target,
                                        next_pinned]() {
    const bool updated = SetEntryPinned(target, next_pinned);
    PostMainResponse(self, response_handle, [response_handle, updated]() {
      xue_hua_cache_cache_host_api_respond_set_pinned(
          response_handle, updated ? TRUE : FALSE);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleRemoveFile(const gchar* key_or_url,
                      XueHuaCacheCacheHostApiResponseHandle* response_handle,
                      gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string target = key_or_url ? key_or_url : "";
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, target]() {
    const bool removed = RemoveEntry(target);
    PostMainResponse(self, response_handle, [response_handle, removed]() {
      xue_hua_cache_cache_host_api_respond_remove_file(
          response_handle, removed ? TRUE : FALSE);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleRemoveByTag(const gchar* tag,
                       XueHuaCacheCacheHostApiResponseHandle* response_handle,
                       gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::string target_tag = tag ? tag : "";
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, target_tag]() {
    const int64_t count = RemoveEntriesByTag(target_tag);
    PostMainResponse(self, response_handle, [response_handle, count]() {
      xue_hua_cache_cache_host_api_respond_remove_by_tag(response_handle,
                                                         count);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleRemoveExpired(XueHuaCacheCacheHostApiResponseHandle* response_handle,
                         gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle]() {
    const int64_t removed = RemoveExpiredEntries();
    CleanupExpiredPartialFiles(GetCacheRootDir(false), GetActiveDownloadKeys());
    PostMainResponse(self, response_handle, [response_handle, removed]() {
      xue_hua_cache_cache_host_api_respond_remove_expired(response_handle,
                                                          removed);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleTrimToSize(int64_t max_bytes,
                      XueHuaCacheCacheHostApiResponseHandle* response_handle,
                      gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, max_bytes]() {
    const int64_t evicted = TrimCacheToSize(max_bytes);
    PostMainResponse(self, response_handle, [response_handle, evicted]() {
      xue_hua_cache_cache_host_api_respond_trim_to_size(response_handle,
                                                        evicted);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleClearAll(gboolean include_pinned,
                    XueHuaCacheCacheHostApiResponseHandle* response_handle,
                    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const bool clear_pinned = include_pinned != FALSE;
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, clear_pinned]() {
    const int64_t count = ClearAllEntries(clear_pinned);
    PostMainResponse(self, response_handle, [response_handle, count]() {
      xue_hua_cache_cache_host_api_respond_clear_all(response_handle, count);
    });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleListEntries(const gchar* tag,
                       gboolean include_expired,
                       XueHuaCacheCacheHostApiResponseHandle* response_handle,
                       gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  const std::optional<std::string> tag_opt =
      tag ? std::optional<std::string>(tag) : std::nullopt;
  const bool keep_expired = include_expired != FALSE;
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle, tag_opt,
                                        keep_expired]() {
    std::vector<LinuxCacheRecord> filtered =
        ListCacheEntries(tag_opt, keep_expired);
    PostMainResponse(
        self, response_handle,
        [response_handle, filtered = std::move(filtered)]() {
          g_autoptr(FlValue) list = fl_value_new_list();
          for (const auto& r : filtered) {
            g_autoptr(XueHuaCacheWireCacheEntry) wire = r.ToWireEntry();
            fl_value_append_take(
                list, fl_value_new_custom_object(
                          xue_hua_cache_wire_cache_entry_type_id,
                          G_OBJECT(wire)));
          }
          xue_hua_cache_cache_host_api_respond_list_entries(response_handle,
                                                            list);
        });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

void HandleGetStats(XueHuaCacheCacheHostApiResponseHandle* response_handle,
                    gpointer user_data) {
  auto* self = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(user_data);
  g_object_ref(self);
  g_object_ref(response_handle);

  const bool queued = GetIoPool().Post([self, response_handle]() {
    CacheStatsSnapshot snap = CollectCacheStats();
    PostMainResponse(
        self, response_handle,
        [response_handle, snap = std::move(snap)]() {
          g_autoptr(FlValue) bytes_by_tag = fl_value_new_map();
          for (const auto& tkv : snap.bytes_by_tag) {
            fl_value_set_string_take(bytes_by_tag, tkv.first.c_str(),
                                     fl_value_new_int(tkv.second));
          }
          g_autoptr(XueHuaCacheWireCacheStats) stats =
              xue_hua_cache_wire_cache_stats_new(
                  snap.total_entries, snap.total_bytes, snap.expired_count,
                  snap.pinned_count, snap.max_bytes, snap.cache_dir.c_str(),
                  snap.hits, snap.misses, snap.evictions, bytes_by_tag);
          xue_hua_cache_cache_host_api_respond_get_stats(response_handle,
                                                         stats);
        });
    g_object_unref(response_handle);
    g_object_unref(self);
  });
  if (!queued) {
    g_object_unref(response_handle);
    g_object_unref(self);
  }
}

XueHuaCacheCacheHostApiGetCapabilitiesResponse* HandleGetCapabilities(
    gpointer /*user_data*/) {
  return get_capabilities_response();
}

const XueHuaCacheCacheHostApiVTable kCacheHostApiVTable = {
    HandleConfigure,
    HandleDownloadFile,
    HandlePrefetchAll,
    HandleCancelDownload,
    HandlePauseDownload,
    HandleListIncompleteDownloads,
    HandleClearIncompleteDownloads,
    HandleGetFileFromCache,
    HandleReadCacheBytes,
    HandleContainsKey,
    HandlePutBytes,
    HandlePutFile,
    HandleSetPinned,
    HandleRemoveFile,
    HandleRemoveByTag,
    HandleRemoveExpired,
    HandleTrimToSize,
    HandleClearAll,
    HandleListEntries,
    HandleGetStats,
    HandleGetCapabilities,
};

}  // namespace

XueHuaCacheCacheHostApiGetCapabilitiesResponse* get_capabilities_response() {
  const std::string default_root = xue_hua_cache::GetCacheRootDir(false);
  g_autoptr(XueHuaCacheWireCachePlatformCapabilities) caps =
      xue_hua_cache_wire_cache_platform_capabilities_new(
          "linux", TRUE, TRUE, TRUE, FALSE,
          "XDG_CACHE_HOME + Async curl pipes + POSIX pwrite + GChecksum",
          default_root.c_str(), TRUE, TRUE);
  return xue_hua_cache_cache_host_api_get_capabilities_response_new(caps);
}

XueHuaCacheCacheHostApiCancelDownloadResponse* cancel_download_response(
    const gchar* key_or_url,
    gboolean delete_partial) {
  const std::string target = key_or_url ? key_or_url : "";
  const bool canceled =
      xue_hua_cache::CancelInFlightDownload(target, delete_partial != FALSE);
  return xue_hua_cache_cache_host_api_cancel_download_response_new(
      canceled ? TRUE : FALSE);
}

XueHuaCacheCacheHostApiPauseDownloadResponse* pause_download_response(
    const gchar* key_or_url) {
  const std::string target = key_or_url ? key_or_url : "";
  const bool paused = xue_hua_cache::PauseInFlightDownload(target);
  return xue_hua_cache_cache_host_api_pause_download_response_new(
      paused ? TRUE : FALSE);
}

static void xue_hua_navite_cache_manager_plugin_dispose(GObject* object) {
  XueHuaNaviteCacheManagerPlugin* self =
      XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(object);
  self->disposed.store(true, std::memory_order_release);
  xue_hua_cache::FlushIndexNow();
  if (self->messenger) {
    xue_hua_cache_cache_host_api_clear_method_handlers(self->messenger,
                                                       nullptr);
  }
  g_clear_object(&self->flutter_api);
  g_clear_object(&self->messenger);
  G_OBJECT_CLASS(xue_hua_navite_cache_manager_plugin_parent_class)
      ->dispose(object);
}

static void xue_hua_navite_cache_manager_plugin_class_init(
    XueHuaNaviteCacheManagerPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = xue_hua_navite_cache_manager_plugin_dispose;
}

static void xue_hua_navite_cache_manager_plugin_init(
    XueHuaNaviteCacheManagerPlugin* self) {
  self->messenger = nullptr;
  self->flutter_api = nullptr;
  self->disposed.store(false, std::memory_order_relaxed);
}

void xue_hua_navite_cache_manager_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  XueHuaNaviteCacheManagerPlugin* plugin = XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN(
      g_object_new(xue_hua_navite_cache_manager_plugin_get_type(), nullptr));

  FlBinaryMessenger* messenger = fl_plugin_registrar_get_messenger(registrar);
  plugin->messenger =
      static_cast<FlBinaryMessenger*>(g_object_ref(messenger));
  plugin->flutter_api =
      xue_hua_cache_cache_progress_flutter_api_new(messenger, nullptr);

  xue_hua_cache_cache_host_api_set_method_handlers(
      messenger, nullptr, &kCacheHostApiVTable, g_object_ref(plugin),
      g_object_unref);

  g_object_unref(plugin);
}
