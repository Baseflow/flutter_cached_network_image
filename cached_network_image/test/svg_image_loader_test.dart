import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:cached_network_image/src/image_provider/_image_loader.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
import 'package:file/memory.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'fake_cache_manager.dart';
import 'image_data.dart';

const _simpleSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24">'
    '<rect width="24" height="24" fill="#ff0000"/>'
    '</svg>';

const _xmlSvg =
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">'
    '<circle cx="8" cy="8" r="8" fill="#00ff00"/>'
    '</svg>';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCacheManager cacheManager;
  late ImageLoader imageLoader;

  setUp(() {
    cacheManager = FakeCacheManager();
    imageLoader = ImageLoader();
  });

  void stubFile(String url, String fileName, List<int> bytes) {
    when(
      () => cacheManager.getFileStream(
        url,
        key: any(named: 'key'),
        headers: any(named: 'headers'),
        withProgress: any(named: 'withProgress'),
      ),
    ).thenAnswer((_) async* {
      final file = MemoryFileSystem().systemTempDirectory.childFile(fileName);
      await file.writeAsBytes(bytes);
      yield FileInfo(
        file,
        FileSource.Online,
        DateTime.now().add(const Duration(days: 1)),
        url,
      );
    });
  }

  test('decodes SVG detected by .svg file extension', () async {
    const url = 'https://example.com/icon.svg';
    stubFile(url, 'icon.svg', utf8.encode(_simpleSvg));

    var rasterDecodeCalled = false;
    final chunkEvents = StreamController<ImageChunkEvent>.broadcast();

    final codecs = await imageLoader
        .loadImageAsync(
          url,
          null,
          chunkEvents,
          (
            ui.ImmutableBuffer buffer, {
            ui.TargetImageSize Function(int, int)? getTargetSize,
          }) async {
            rasterDecodeCalled = true;
            return ui.instantiateImageCodecFromBuffer(buffer);
          },
          cacheManager,
          null,
          null,
          null,
          ImageRenderMethodForWeb.HtmlImage,
          () {},
        )
        .toList();

    expect(rasterDecodeCalled, isFalse);
    expect(codecs, hasLength(1));

    final codec = codecs.single;
    expect(codec.frameCount, 1);
    expect(codec.repetitionCount, 0);

    final frame = await codec.getNextFrame();
    expect(frame.duration, Duration.zero);
    expect(frame.image.width, greaterThan(0));
    expect(frame.image.height, greaterThan(0));

    frame.image.dispose();
    codec.dispose();
  });

  test(
    'decodes SVG detected by XML/SVG content without .svg extension',
    () async {
      const url = 'https://example.com/image-no-ext';
      stubFile(url, 'cached_blob', utf8.encode(_xmlSvg));

      var rasterDecodeCalled = false;
      final chunkEvents = StreamController<ImageChunkEvent>.broadcast();

      final codecs = await imageLoader
          .loadImageAsync(
            url,
            null,
            chunkEvents,
            (
              ui.ImmutableBuffer buffer, {
              ui.TargetImageSize Function(int, int)? getTargetSize,
            }) async {
              rasterDecodeCalled = true;
              return ui.instantiateImageCodecFromBuffer(buffer);
            },
            cacheManager,
            null,
            null,
            null,
            ImageRenderMethodForWeb.HtmlImage,
            () {},
          )
          .toList();

      expect(rasterDecodeCalled, isFalse);
      expect(codecs, hasLength(1));

      final frame = await codecs.single.getNextFrame();
      expect(frame.image.width, greaterThan(0));
      expect(frame.image.height, greaterThan(0));

      frame.image.dispose();
      codecs.single.dispose();
    },
  );

  test(
    'returns a valid codec on repeated loads of the same SVG path',
    () async {
      const url = 'https://example.com/cached.svg';
      stubFile(url, 'cached_reuse.svg', utf8.encode(_simpleSvg));

      Future<ui.Codec> loadOnce() async {
        final chunkEvents = StreamController<ImageChunkEvent>.broadcast();
        final codecs = await imageLoader
            .loadImageAsync(
              url,
              null,
              chunkEvents,
              (
                ui.ImmutableBuffer buffer, {
                ui.TargetImageSize Function(int, int)? getTargetSize,
              }) => ui.instantiateImageCodecFromBuffer(buffer),
              cacheManager,
              null,
              null,
              null,
              ImageRenderMethodForWeb.HtmlImage,
              () {},
            )
            .toList();
        return codecs.single;
      }

      final firstCodec = await loadOnce();
      final firstFrame = await firstCodec.getNextFrame();
      firstFrame.image.dispose();
      firstCodec.dispose();

      final secondCodec = await loadOnce();
      final secondFrame = await secondCodec.getNextFrame();
      expect(secondFrame.image.width, greaterThan(0));
      expect(secondFrame.image.height, greaterThan(0));
      secondFrame.image.dispose();
      secondCodec.dispose();
    },
  );

  test('falls back to raster decode for non-SVG images', () async {
    const url = 'https://example.com/pixel.png';
    stubFile(url, 'pixel.png', kTransparentImage);

    var rasterDecodeCalled = false;
    final chunkEvents = StreamController<ImageChunkEvent>.broadcast();

    final codecs = await imageLoader
        .loadImageAsync(
          url,
          null,
          chunkEvents,
          (
            ui.ImmutableBuffer buffer, {
            ui.TargetImageSize Function(int, int)? getTargetSize,
          }) async {
            rasterDecodeCalled = true;
            return ui.instantiateImageCodecFromBuffer(buffer);
          },
          cacheManager,
          null,
          null,
          null,
          ImageRenderMethodForWeb.HtmlImage,
          () {},
        )
        .toList();

    expect(rasterDecodeCalled, isTrue);
    expect(codecs, hasLength(1));
    codecs.single.dispose();
  });
}
