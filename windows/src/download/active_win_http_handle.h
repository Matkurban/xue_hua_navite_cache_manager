#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_ACTIVE_WIN_HTTP_HANDLE_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_ACTIVE_WIN_HTTP_HANDLE_H_

#include <mutex>

namespace xue_hua_navite_cache_manager {

/// 带归属权防重复关闭保护的活跃 WinHTTP 请求句柄包装器。
///
/// Ownership-guarded wrapper around an active WinHTTP `HINTERNET` request handle
/// that prevents double `WinHttpCloseHandle` across concurrent cancel/cleanup paths.
struct ActiveWinHttpHandle {
  std::mutex mu;
  void* request_handle = nullptr;
  bool closed = false;

  /// 线程安全地关闭底层请求句柄（最多执行一次）/ Thread-safely closes the handle at most once.
  void CloseOnce();
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_ACTIVE_WIN_HTTP_HANDLE_H_
