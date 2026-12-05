#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN_PRIVATE_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN_PRIVATE_H_

#include <flutter_linux/flutter_linux.h>

#include "include/xue_hua_navite_cache_manager/xue_hua_navite_cache_manager_plugin.h"
#include "messages.g.h"

/**
 * 获取 Linux 宿主平台能力响应（供单元测试调用）。
 *
 * Returns the Linux host platform capabilities response (exposed for unit tests).
 *
 * @return 新建的 Pigeon 能力响应对象 / Newly allocated capabilities response.
 */
XueHuaCacheCacheHostApiGetCapabilitiesResponse* get_capabilities_response();

/**
 * 取消进行中的下载任务（供单元测试调用）。
 *
 * Cancels an in-flight download task (exposed for unit tests).
 *
 * @param key_or_url 缓存键或 URL / Cache key or URL.
 * @param delete_partial 是否删除未完成断点文件 / Whether to delete partial checkpoint files.
 * @return 取消结果响应对象 / Cancellation response object.
 */
XueHuaCacheCacheHostApiCancelDownloadResponse* cancel_download_response(
    const gchar* key_or_url,
    gboolean delete_partial);

/**
 * 暂停进行中的下载任务并保留断点（供单元测试调用）。
 *
 * Pauses an in-flight download task while preserving its disk checkpoint
 * (exposed for unit tests).
 *
 * @param key_or_url 缓存键或 URL / Cache key or URL.
 * @return 暂停结果响应对象 / Pause response object.
 */
XueHuaCacheCacheHostApiPauseDownloadResponse* pause_download_response(
    const gchar* key_or_url);

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_PLUGIN_PRIVATE_H_
