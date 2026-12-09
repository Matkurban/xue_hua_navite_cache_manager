#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "active_win_http_handle.h"

#include <windows.h>
#include <winhttp.h>

namespace xue_hua_navite_cache_manager {

void ActiveWinHttpHandle::CloseOnce() {
  HINTERNET to_close = nullptr;
  {
    std::lock_guard<std::mutex> lock(mu);
    if (!closed && request_handle != nullptr) {
      to_close = static_cast<HINTERNET>(request_handle);
      request_handle = nullptr;
      closed = true;
    } else {
      closed = true;
    }
  }
  if (to_close != nullptr) {
    WinHttpCloseHandle(to_close);
  }
}

}  // namespace xue_hua_navite_cache_manager
