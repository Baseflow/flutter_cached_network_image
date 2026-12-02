import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui';

import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart';
import 'package:cached_network_image_platform_interface'
    '/cached_network_image_platform_interface.dart'
    as platform
    show ImageLoader;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// ImageLoader class to load images on IO platforms.
class ImageLoader implements platform.ImageLoader {
  @Deprecated('Use loadImageAsync instead')
  @override
  Stream<ui.Codec> loadBufferAsync(
    String url,
    String? cacheKey,
    StreamController<ImageChunkEvent> chunkEvents,
    DecoderBufferCallback decode,
    BaseCacheManager cacheManager,
    int? maxHeight,
    int? maxWidth,
    Map<String, String>? headers,
    ImageRenderMethodForWeb imageRenderMethodForWeb,
    VoidCallback evictImage,
  ) {
    return _load(
      url,
      cacheKey,
      chunkEvents,
      (bytes) async {
        final buffer = await ImmutableBuffer.fromUint8List(bytes);
        return decode(buffer);
      },
      cacheManager,
      maxHeight,
      maxWidth,
      headers,
      imageRenderMethodForWeb,
      evictImage,
    );
  }

  @override
  Stream<ui.Codec> loadImageAsync(
    String url,
    String? cacheKey,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
    BaseCacheManager cacheManager,
    int? maxHeight,
    int? maxWidth,
    Map<String, String>? headers,
    ImageRenderMethodForWeb imageRenderMethodForWeb,
    VoidCallback evictImage,
  ) {
    return _load(
      url,
      cacheKey,
      chunkEvents,
      (bytes) async {
        final buffer = await ImmutableBuffer.fromUint8List(bytes);
        return decode(buffer);
      },
      cacheManager,
      maxHeight,
      maxWidth,
      headers,
      imageRenderMethodForWeb,
      evictImage,
    );
  }

  Stream<ui.Codec> _load(
    String url,
    String? cacheKey,
    StreamController<ImageChunkEvent> chunkEvents,
    Future<ui.Codec> Function(Uint8List) decode,
    BaseCacheManager cacheManager,
    int? maxHeight,
    int? maxWidth,
    Map<String, String>? headers,
    ImageRenderMethodForWeb imageRenderMethodForWeb,
    VoidCallback evictImage,
  ) async* {
    try {
      assert(
        cacheManager is ImageCacheManager ||
            (maxWidth == null && maxHeight == null),
        'To resize the image with a CacheManager the '
        'CacheManager needs to be an ImageCacheManager. maxWidth and '
        'maxHeight will be ignored when a normal CacheManager is used.',
      );

      final stream = cacheManager is ImageCacheManager
          ? cacheManager.getImageFile(
              url,
              maxHeight: maxHeight,
              maxWidth: maxWidth,
              withProgress: true,
              headers: headers,
              key: cacheKey,
            )
          : cacheManager.getFileStream(
              url,
              withProgress: true,
              headers: headers,
              key: cacheKey,
            );

      await for (final result in stream) {
        if (result is DownloadProgress) {
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: result.downloaded,
              expectedTotalBytes: result.totalSize,
            ),
          );
        }
        if (result is FileInfo) {
          final file = result.file;
          final bytes = await file.readAsBytes();

          // Check if the file is an SVG
          if (_isSvg(file.path, bytes)) {
            final codec = await _decodeSvg(file.path, bytes);
            yield codec;
          } else {
            final decoded = await decode(bytes);
            yield decoded;
          }
        }
      }
    } on Object catch (error, stackTrace) {
      // Depending on where the exception was thrown, the image cache may not
      // have had a chance to track the key in the cache at all.
      // Schedule a microtask to give the cache a chance to add the key.
      scheduleMicrotask(() {
        evictImage();
      });
      yield* Stream.error(error, stackTrace);
    } finally {
      await chunkEvents.close();
    }
  }

  bool _isSvg(String filePath, Uint8List bytes) {
    // Check by file extension
    if (filePath.toLowerCase().endsWith('.svg')) {
      return true;
    }

    // Check by content (SVG files start with XML declaration or <svg)
    final content = String.fromCharCodes(bytes.take(64));
    final trimmed = content.trimLeft();
    if (trimmed.startsWith('<?xml') ||
        trimmed.startsWith('<svg') ||
        trimmed.startsWith('<!DOCTYPE svg')) {
      return true;
    }

    return false;
  }

  Future<ui.Codec> _decodeSvg(String path, Uint8List bytes) async {
    final cache = _SvgPictureCache.instance;
    var image = cache.get(path);
    if (image == null) {
      final pictureInfo = await vg.loadPicture(SvgBytesLoader(bytes), null);
      final picture = pictureInfo.picture;
      try {
        final scale =
            ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ??
            1.0;
        final size = pictureInfo.size;

        final targetWidth = (size.width * scale).ceil();
        final targetHeight = (size.height * scale).ceil();

        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);

        canvas.scale(scale);
        canvas.drawPicture(picture);

        final recorded = recorder.endRecording();
        try {
          image = await recorded.toImage(
            targetWidth > 0 ? targetWidth : 1,
            targetHeight > 0 ? targetHeight : 1,
          );
        } finally {
          recorded.dispose();
        }
        cache.put(path, image);
      } finally {
        picture.dispose();
      }
    }

    // Create a single-frame codec with its own cloned handle so cache eviction
    // does not invalidate an in-flight codec.
    return _SingleFrameCodec(image.clone());
  }
}

/// A simple single-frame codec for SVG images.
class _SingleFrameCodec implements ui.Codec {
  _SingleFrameCodec(this._image);

  final ui.Image _image;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() async {
    return _SingleFrameInfo(_image.clone());
  }

  @override
  void dispose() {
    _image.dispose();
  }
}

class _SingleFrameInfo implements ui.FrameInfo {
  _SingleFrameInfo(this._image);

  final ui.Image _image;

  @override
  ui.Image get image => _image;

  @override
  Duration get duration => Duration.zero;
}

class _SvgPictureCache {
  _SvgPictureCache._();

  static final instance = _SvgPictureCache._();

  final _cache = <String, ui.Image>{};
  final _lru = <String>[];
  final int maxEntries = 50;

  ui.Image? get(String key) {
    final value = _cache[key];
    if (value != null) {
      _lru.remove(key);
      _lru.add(key);
    }
    return value;
  }

  void put(String key, ui.Image image) {
    if (_cache.containsKey(key)) return;

    if (_cache.length >= maxEntries) {
      final oldest = _lru.removeAt(0);
      _cache.remove(oldest)?.dispose();
    }

    _cache[key] = image;
    _lru.add(key);
  }
}
