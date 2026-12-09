#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_PUT_OPERATION_RESULT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_PUT_OPERATION_RESULT_H_

#include <string>

#include "../model/linux_cache_record.h"

namespace xue_hua_cache {

/// 直接写入字节或本地文件到缓存后的执行结果。
/// Result returned when storing raw bytes or a local file into cache.
struct PutOperationResult {
  bool ok = false;
  std::string error_code;
  std::string error_message;
  LinuxCacheRecord entry;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_PUT_OPERATION_RESULT_H_
