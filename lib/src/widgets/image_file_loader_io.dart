import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// 按原始尺寸与目标最大宽高计算等比下采样尺寸，且永不放大原图。
///
/// Computes aspect-ratio-preserving downsample bounds without upscaling small images.
///
/// 参数 / Parameters:
/// - [intrinsicWidth]: 图像原始像素宽度 / Intrinsic image width in pixels.
/// - [intrinsicHeight]: 图像原始像素高度 / Intrinsic image height in pixels.
/// - [maxWidth]: 可选目标最大宽度（像素）/ Optional maximum width in pixels.
/// - [maxHeight]: 可选目标最大高度（像素）/ Optional maximum height in pixels.
///
/// 返回 / Returns:
/// 计算后的 [ui.TargetImageSize] / Computed [ui.TargetImageSize].
ui.TargetImageSize _computeTargetImageSize(
  int intrinsicWidth,
  int intrinsicHeight,
  int? maxWidth,
  int? maxHeight,
) {
  if (intrinsicWidth <= 0 || intrinsicHeight <= 0) {
    return const ui.TargetImageSize();
  }
  double scale = 1.0;
  if (maxWidth != null && maxHeight != null) {
    scale = math.min(maxWidth / intrinsicWidth, maxHeight / intrinsicHeight);
  } else if (maxWidth != null) {
    scale = maxWidth / intrinsicWidth;
  } else if (maxHeight != null) {
    scale = maxHeight / intrinsicHeight;
  }
  if (scale >= 1.0) {
    return const ui.TargetImageSize();
  }
  return ui.TargetImageSize(
    width: (intrinsicWidth * scale).round().clamp(1, 65536),
    height: (intrinsicHeight * scale).round().clamp(1, 65536),
  );
}

/// 直接在 Flutter Engine IO 线程中通过 [filePath] 零拷贝加载图像到 [ui.ImmutableBuffer]，
/// 避免大体积图像字节数组跨越 FFI/JNI/平台通道复制。
///
/// Loads an image file directly from [filePath] into an [ui.ImmutableBuffer]
/// on the Engine IO thread without copying large byte arrays across FFI/JNI/channels.
///
/// 参数 / Parameters:
/// - [filePath]: 本地缓存图像文件的绝对路径 / Absolute local path to the cached image file.
/// - [decode]: Flutter 图像解码回调 / Flutter image decoder callback.
/// - [maxWidth]: 可选目标最大宽度（像素）/ Optional target maximum width in pixels.
/// - [maxHeight]: 可选目标最大高度（像素）/ Optional target maximum height in pixels.
///
/// 返回 / Returns:
/// 解码后的 [ui.Codec] 句柄 / Decoded [ui.Codec] handle.
Future<ui.Codec> loadFileImageCodec(
  String filePath,
  ImageDecoderCallback decode, {
  int? maxWidth,
  int? maxHeight,
}) async {
  final file = File(filePath);
  if (!await file.exists()) {
    throw StateError('Cached image file does not exist: $filePath');
  }
  final length = await file.length();
  if (length <= 0) {
    throw StateError('Cached image file is empty: $filePath');
  }

  final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromFilePath(
    filePath,
  );
  return decode(
    buffer,
    getTargetSize: (maxWidth != null || maxHeight != null)
        ? (int intrinsicWidth, int intrinsicHeight) => _computeTargetImageSize(
            intrinsicWidth,
            intrinsicHeight,
            maxWidth,
            maxHeight,
          )
        : null,
  );
}

/// 将原始字节数组 [bytes] 解码为 [ui.Codec]，并支持可选目标缩放尺寸。
///
/// Decodes raw [bytes] into a [ui.Codec] with optional target dimensions.
///
/// 参数 / Parameters:
/// - [bytes]: 图像原始字节数据 / Raw encoded image bytes.
/// - [decode]: Flutter 图像解码回调 / Flutter image decoder callback.
/// - [maxWidth]: 可选目标最大宽度（像素）/ Optional target maximum width in pixels.
/// - [maxHeight]: 可选目标最大高度（像素）/ Optional target maximum height in pixels.
///
/// 返回 / Returns:
/// 解码后的 [ui.Codec] 句柄 / Decoded [ui.Codec] handle.
Future<ui.Codec> decodeImageBytes(
  Uint8List bytes,
  ImageDecoderCallback decode, {
  int? maxWidth,
  int? maxHeight,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  return decode(
    buffer,
    getTargetSize: (maxWidth != null || maxHeight != null)
        ? (int intrinsicWidth, int intrinsicHeight) => _computeTargetImageSize(
            intrinsicWidth,
            intrinsicHeight,
            maxWidth,
            maxHeight,
          )
        : null,
  );
}
