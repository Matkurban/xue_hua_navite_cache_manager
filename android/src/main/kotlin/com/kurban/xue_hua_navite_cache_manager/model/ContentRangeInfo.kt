package com.kurban.xue_hua_navite_cache_manager

/**
 * 解析后的 HTTP `Content-Range` 响应头信息。
 *
 * Parsed HTTP `Content-Range` response header values.
 */
internal data class ContentRangeInfo(val start: Long, val end: Long, val total: Long)
