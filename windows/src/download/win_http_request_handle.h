#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_WIN_HTTP_REQUEST_HANDLE_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_WIN_HTTP_REQUEST_HANDLE_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>
#include <winhttp.h>

#include <memory>

#include "active_win_http_handle.h"
#include "download_control.h"

namespace xue_hua_navite_cache_manager {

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

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_WIN_HTTP_REQUEST_HANDLE_H_
