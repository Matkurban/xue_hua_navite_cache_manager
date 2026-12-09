#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN_H_

#include <flutter/plugin_registrar_windows.h>

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <queue>
#include <string>
#include <thread>
#include <vector>

#include "messages.g.h"
#include "src/download/chunked_download_engine.h"
#include "src/plugin/event_dispatch_state.h"
#include "src/storage/cache_storage_index.h"

namespace xue_hua_navite_cache_manager {

/// Windows 端 `xue_hua_navite_cache_manager` Pigeon 入口插件。
///
/// Native Windows Pigeon entry-point plugin for `xue_hua_navite_cache_manager`.
///
/// 负责 Flutter 插件注册、平台线程消息派发与 `CacheHostApi` 路由，将核心索引/断点存储与
/// 多线程分片下载分别委托给 `CacheStorageIndex` 与 `ChunkedDownloadEngine`。
///
/// Manages plugin registration, platform-thread dispatch, and `CacheHostApi` routing while
/// delegating disk indexing/partial storage to `CacheStorageIndex` and multi-threaded chunked
/// downloading to `ChunkedDownloadEngine`.
class XueHuaNaviteCacheManagerPlugin : public flutter::Plugin,
                                       public CacheHostApi {
 public:
  /// 将插件注册到 Flutter Windows 注册器 / Registers the plugin with [registrar].
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows* registrar);

  /// 构造插件实例（单元测试中 [registrar] 可为空）/ Constructs a plugin instance.
  explicit XueHuaNaviteCacheManagerPlugin(
      flutter::PluginRegistrarWindows* registrar = nullptr);

  ~XueHuaNaviteCacheManagerPlugin() override;

  XueHuaNaviteCacheManagerPlugin(const XueHuaNaviteCacheManagerPlugin&) =
      delete;
  XueHuaNaviteCacheManagerPlugin& operator=(
      const XueHuaNaviteCacheManagerPlugin&) = delete;

  // CacheHostApi overrides:
  void Configure(
      const WireCacheManagerConfig& config,
      std::function<void(std::optional<FlutterError> reply)> result) override;
  void DownloadFile(
      const WireCacheRequest& request,
      std::function<void(ErrorOr<WireCacheFetchResult> reply)> result) override;
  void PrefetchAll(
      const ::flutter::EncodableList& requests,
      std::function<void(ErrorOr<::flutter::EncodableList> reply)> result)
      override;
  ErrorOr<bool> CancelDownload(const std::string& key_or_url,
                               bool delete_partial) override;
  ErrorOr<bool> PauseDownload(const std::string& key_or_url) override;
  void ListIncompleteDownloads(
      std::function<void(ErrorOr<::flutter::EncodableList> reply)> result)
      override;
  void ClearIncompleteDownloads(
      std::function<void(ErrorOr<int64_t> reply)> result) override;
  void GetFileFromCache(
      const std::string& key_or_url,
      bool ignore_expired,
      std::function<void(ErrorOr<std::optional<WireCacheEntry>> reply)> result)
      override;
  void ReadCacheBytes(
      const std::string& key_or_url,
      bool ignore_expired,
      std::function<void(ErrorOr<std::optional<std::vector<uint8_t>>> reply)>
          result) override;
  void ContainsKey(const std::string& key_or_url,
                   bool ignore_expired,
                   std::function<void(ErrorOr<bool> reply)> result) override;
  void PutBytes(const std::string& key,
                const std::vector<uint8_t>& bytes,
                const std::string* url,
                const std::string* file_extension,
                const std::string* mime_type,
                const std::string* tag,
                const int64_t* ttl_seconds,
                bool pinned,
                std::function<void(ErrorOr<WireCacheEntry> reply)> result)
      override;
  void PutFile(const std::string& key,
               const std::string& source_file_path,
               const std::string* url,
               const std::string* file_extension,
               const std::string* mime_type,
               const std::string* tag,
               const int64_t* ttl_seconds,
               bool pinned,
               std::function<void(ErrorOr<WireCacheEntry> reply)> result)
      override;
  void SetPinned(const std::string& key_or_url,
                 bool pinned,
                 std::function<void(ErrorOr<bool> reply)> result) override;
  void RemoveFile(const std::string& key_or_url,
                  std::function<void(ErrorOr<bool> reply)> result) override;
  void RemoveByTag(
      const std::string& tag,
      std::function<void(ErrorOr<int64_t> reply)> result) override;
  void RemoveExpired(
      std::function<void(ErrorOr<int64_t> reply)> result) override;
  void TrimToSize(
      int64_t max_bytes,
      std::function<void(ErrorOr<int64_t> reply)> result) override;
  void ClearAll(bool include_pinned,
                std::function<void(ErrorOr<int64_t> reply)> result) override;
  void ListEntries(
      const std::string* tag,
      bool include_expired,
      std::function<void(ErrorOr<::flutter::EncodableList> reply)> result)
      override;
  void GetStats(
      std::function<void(ErrorOr<WireCacheStats> reply)> result) override;
  ErrorOr<WireCachePlatformCapabilities> GetCapabilities() override;

 private:
  void EmitProgress(const std::string& key,
                    const std::string& url,
                    WireCacheTransferState state,
                    int64_t bytes_received,
                    int64_t total_bytes,
                    const std::string& file_path = "",
                    const std::string& error_message = "",
                    int64_t speed_bytes_per_second = 0,
                    int64_t active_threads = 0,
                    int64_t completed_chunks = 0,
                    int64_t total_chunks = 0,
                    bool is_chunked = false,
                    bool is_resumed = false);

  void EnsureIoWorkers(int workers);
  void IoWorkerLoop();
  void PostIoJob(std::function<void()> job);

  void PostToPlatformThread(std::function<void()> task);
  void StartPlatformDispatcher();
  void StopPlatformDispatcher();

  std::shared_ptr<EventDispatchState> CopyEventState() const;

  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  mutable std::mutex event_state_mu_;
  std::shared_ptr<EventDispatchState> event_state_;
  void* platform_hwnd_ = nullptr;

  std::unique_ptr<CacheStorageIndex> storage_;
  std::unique_ptr<ChunkedDownloadEngine> download_engine_;

  std::mutex io_pool_mutex_;
  std::condition_variable io_pool_cv_;
  std::queue<std::function<void()>> io_jobs_;
  std::vector<std::thread> io_workers_;
  bool io_pool_stopping_ = false;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN_H_
