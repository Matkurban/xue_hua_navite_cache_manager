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

/// Web 平台不支持从本地文件系统路径直接加载图像时的占位桩函数。
///
/// Platform-incompatible stub for loading image bytes from a local filesystem path on Web.
///
/// 参数 / Parameters:
/// - [filePath]: 本地文件绝对路径 / Absolute local file path.
/// - [decode]: Flutter 图像解码回调 / Flutter image decoder callback.
/// - [maxWidth]: 可选目标最大宽度（像素）/ Optional target maximum width in pixels.
/// - [maxHeight]: 可选目标最大高度（像素）/ Optional target maximum height in pixels.
///
/// 返回 / Returns:
/// 在 Web 平台上始终抛出 [UnsupportedError] / Always throws [UnsupportedError] on Web.
Future<ui.Codec> loadFileImageCodec(
  String filePath,
  ImageDecoderCallback decode, {
  int? maxWidth,
  int? maxHeight,
}) {
  throw UnsupportedError(
    'Direct file system image loading is not supported on Web.',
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
