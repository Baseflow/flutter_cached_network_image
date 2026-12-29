// Copyright 2020 Rene Floor. All rights reserved.
// Use of this source code is governed by a MIT-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show Codec, FrameInfo, Image;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'fake_cache_manager.dart';
import 'image_data.dart';
import 'rendering_tester.dart';

void main() {
  TestRenderingFlutterBinding();

  late FakeCacheManager cacheManager;

  setUp(() {
    cacheManager = FakeCacheManager();
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  test('minFrameDuration participates in provider equality and hashCode', () {
    final provider = CachedNetworkImageProvider(
      'animation',
      minFrameDuration: const Duration(milliseconds: 20),
    );
    final sameProvider = CachedNetworkImageProvider(
      'animation',
      minFrameDuration: const Duration(milliseconds: 20),
    );
    final differentProvider = CachedNetworkImageProvider(
      'animation',
      minFrameDuration: const Duration(milliseconds: 30),
    );
    final defaultProvider = CachedNetworkImageProvider('animation');

    expect(provider, sameProvider);
    expect(provider.hashCode, sameProvider.hashCode);
    expect(provider, isNot(differentProvider));
    expect(provider, isNot(defaultProvider));
  });

  test('toString distinguishes non-null frame durations', () {
    expect(
      CachedNetworkImageProvider('animation').toString(),
      'CachedNetworkImageProvider("animation", scale: 1.0)',
    );
    for (final milliseconds in [0, 20, 100]) {
      final minimum = Duration(milliseconds: milliseconds);
      expect(
        CachedNetworkImageProvider(
          'animation',
          minFrameDuration: minimum,
        ).toString(),
        'CachedNetworkImageProvider("animation", scale: 1.0, '
        'minFrameDuration: $minimum)',
      );
    }
  });

  for (final minimum in [null, const Duration(milliseconds: 100)]) {
    for (final cacheKey in [null, 'custom-key']) {
      test('evicts matching timing $minimum and key $cacheKey', () async {
        const url = 'animation';
        final scale = cacheKey == null ? 1.0 : 2.0;
        final provider = CachedNetworkImageProvider(
          url,
          cacheKey: cacheKey,
          scale: scale,
          minFrameDuration: minimum,
        );
        final other = CachedNetworkImageProvider(
          url,
          cacheKey: cacheKey,
          scale: scale,
          minFrameDuration: const Duration(milliseconds: 20),
        );
        for (final key in [provider, other]) {
          final image = await createTestImage(width: 1, height: 1);
          imageCache.putIfAbsent(
            key,
            () => OneFrameImageStreamCompleter(
              Future.value(ImageInfo(image: image)),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          expect(imageCache.statusForKey(key).keepAlive, isTrue);
        }
        when(
          () => cacheManager.removeFile(cacheKey ?? url),
        ).thenAnswer((_) async {});

        expect(
          await CachedNetworkImage.evictFromCache(
            url,
            cacheKey: cacheKey,
            cacheManager: cacheManager,
            scale: scale,
            minFrameDuration: const Duration(milliseconds: 150),
          ),
          isFalse,
        );
        expect(imageCache.statusForKey(provider).keepAlive, isTrue);
        expect(
          await CachedNetworkImage.evictFromCache(
            url,
            cacheKey: cacheKey,
            cacheManager: cacheManager,
            scale: scale,
            minFrameDuration: minimum,
          ),
          isTrue,
        );
        expect(imageCache.statusForKey(provider).untracked, isTrue);
        expect(imageCache.statusForKey(other).keepAlive, isTrue);
        verify(() => cacheManager.removeFile(cacheKey ?? url)).called(2);
      });
    }

    for (final useBuffer in [false, true]) {
      test('passes $minimum to completer (loadBuffer: $useBuffer)', () async {
        const url = 'animation';
        // No bytes are needed: inspect the completer built by each entry point.
        when(
          () => cacheManager.getFileStream(
            url,
            key: any(named: 'key'),
            headers: any(named: 'headers'),
            withProgress: any(named: 'withProgress'),
          ),
        ).thenAnswer((_) => const Stream<FileResponse>.empty());
        final provider = CachedNetworkImageProvider(
          url,
          cacheManager: cacheManager,
          minFrameDuration: minimum,
        );
        final ImageStreamCompleter completer;
        if (useBuffer) {
          // ignore: deprecated_member_use_from_same_package
          completer = provider.loadBuffer(
            provider,
            (buffer, {cacheWidth, cacheHeight, allowUpscaling = false}) =>
                throw StateError('Unexpected decode'),
          );
        } else {
          completer = provider.loadImage(
            provider,
            (buffer, {getTargetSize}) => throw StateError('Unexpected decode'),
          );
        }
        final listener = ImageStreamListener((info, _) => info.dispose());
        completer.addListener(listener);
        addTearDown(() => completer.removeListener(listener));
        expect(
          completer,
          isA<MultiImageStreamCompleter>().having(
            (value) => value.minFrameDuration,
            'minFrameDuration',
            minimum,
          ),
        );
        await Future<void>.delayed(Duration.zero);
      }, skip: isBrowser); // The web loader does not use the fake file stream.
    }
  }

  test(
    'Expect thrown exception with statusCode - evicts from cache',
    () async {
      const requestUrl = 'foo-url';
      cacheManager.throwsNotFound(requestUrl);

      final caughtError = Completer<dynamic>();

      final ImageProvider imageProvider = CachedNetworkImageProvider(
        nonconst(requestUrl),
        cacheManager: cacheManager,
      );
      expect(imageCache.pendingImageCount, 0);
      expect(imageCache.statusForKey(imageProvider).untracked, true);

      final result = imageProvider.resolve(ImageConfiguration.empty);

      expect(imageCache.pendingImageCount, 1);
      expect(imageCache.statusForKey(imageProvider).pending, true);

      result.addListener(
        ImageStreamListener(
          (ImageInfo info, bool syncCall) {},
          onError: (Object error, StackTrace? stackTrace) {
            caughtError.complete(error);
          },
        ),
      );

      final dynamic err = await caughtError.future;

      expect(imageCache.pendingImageCount, 0);
      expect(imageCache.statusForKey(imageProvider).untracked, true);

      expect(
        err,
        isA<HttpExceptionWithStatus>()
            .having(
              (HttpExceptionWithStatus e) => e.statusCode,
              'statusCode',
              404,
            )
            .having(
              (HttpExceptionWithStatus e) => e.uri,
              'uri',
              Uri.parse(requestUrl),
            ),
      );
    },
    skip: isBrowser,
  ); // Browser implementation does not use HTTP client but an <img> tag.

  test('Propagates http client errors during resolve()', () async {
    var uncaught = false;
    var url = 'asdasdasdas';
    cacheManager.throwsNotFound(url);

    await runZoned(
      () async {
        final ImageProvider imageProvider = CachedNetworkImageProvider(
          url,
          cacheManager: cacheManager,
        );
        final caughtError = Completer<bool>();
        FlutterError.onError = (FlutterErrorDetails details) {
          throw Error();
        };
        final result = imageProvider.resolve(ImageConfiguration.empty);
        result.addListener(
          ImageStreamListener(
            (ImageInfo info, bool syncCall) {},
            onError: (Object error, StackTrace? stackTrace) {
              caughtError.complete(true);
            },
          ),
        );
        expect(await caughtError.future, true);
      },
      zoneSpecification: ZoneSpecification(
        handleUncaughtError:
            (
              Zone zone,
              ZoneDelegate zoneDelegate,
              Zone parent,
              Object error,
              StackTrace stackTrace,
            ) {
              uncaught = true;
            },
      ),
    );
    expect(uncaught, false);
  });

  test('Notifies listeners of chunk events', () async {
    final imageAvailable = Completer<void>();
    var url = 'foo';
    var expectedResult = cacheManager.returns(url, kTransparentImage);

    final ImageProvider imageProvider = CachedNetworkImageProvider(
      nonconst('foo'),
      cacheManager: cacheManager,
    );
    final result = imageProvider.resolve(ImageConfiguration.empty);
    final events = <ImageChunkEvent>[];
    result.addListener(
      ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          imageAvailable.complete();
        },
        onChunk: (ImageChunkEvent event) {
          events.add(event);
        },
        onError: (Object error, StackTrace? stackTrace) {
          imageAvailable.completeError(error, stackTrace);
        },
      ),
    );
    await imageAvailable.future;
    expect(events.length, expectedResult.chunks);
    for (var i = 0; i < events.length; i++) {
      expect(
        events[i].cumulativeBytesLoaded,
        math.min((i + 1) * expectedResult.chunkSize, kTransparentImage.length),
      );
      expect(events[i].expectedTotalBytes, kTransparentImage.length);
    }
  }, skip: isBrowser); // Browser loads images through <img> not Http.

  test('Notifies listeners with the image URL as debug label', () async {
    final url = 'debug-label-url';
    cacheManager.returns(url, kTransparentImage);

    final ImageProvider imageProvider = CachedNetworkImageProvider(
      url,
      cacheManager: cacheManager,
    );
    final result = imageProvider.resolve(ImageConfiguration.empty);
    final imageInfo = Completer<ImageInfo>();
    result.addListener(
      ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          imageInfo.complete(image);
        },
        onError: (Object error, StackTrace? stackTrace) {
          imageInfo.completeError(error, stackTrace);
        },
      ),
    );

    expect((await imageInfo.future).debugLabel, url);
  }, skip: isBrowser); // Browser loads images through <img> not Http.

  group('errorListener', () {
    test('does not keep the image alive after listeners are removed', () async {
      cacheManager.returns('live', kTransparentImage);
      final provider = CachedNetworkImageProvider(
        'live',
        cacheManager: cacheManager,
        errorListener: (_) {},
      );
      final completer = provider.resolve(ImageConfiguration.empty).completer!;
      final listener = await _listenForImage(completer);
      expect(imageCache.statusForKey(provider).live, true);

      completer.removeListener(listener);
      expect(imageCache.statusForKey(provider).live, false);
    });

    test(
      'receives load errors without reporting them to FlutterError',
      () async {
        cacheManager.throwsNotFound('not-found');
        final reported = _captureFlutterErrors();
        final caught = Completer<Object>();
        CachedNetworkImageProvider(
          'not-found',
          cacheManager: cacheManager,
          errorListener: caught.complete,
        ).resolve(ImageConfiguration.empty);

        expect(await caught.future, isA<HttpExceptionWithStatus>());
        expect(reported, isEmpty);
      },
    );

    test('receives a refresh error after a stale image was shown', () async {
      cacheManager.returnsStale('stale-404', kTransparentImage);
      final reported = _captureFlutterErrors();
      final caught = Completer<Object>();
      final completer = CachedNetworkImageProvider(
        'stale-404',
        cacheManager: cacheManager,
        errorListener: caught.complete,
      ).resolve(ImageConfiguration.empty).completer!;
      // The widget goes away before the refresh fails.
      completer.removeListener(await _listenForImage(completer));

      expect(await caught.future, isA<HttpExceptionWithStatus>());
      expect(reported, isEmpty);
    });

    for (final staleCodec in ['decoded', 'animated', 'none']) {
      test('receives a frame error from a refreshed file '
          '(stale codec: $staleCodec)', () async {
        // With no fake codecs, the engine decodes a refreshed PNG whose image
        // data is corrupt, so its codec is created but its first frame fails.
        final realCodecs = staleCodec == 'none';
        cacheManager.returnsStale(
          'refresh-decode',
          kTransparentImage,
          refreshedData: realCodecs
              ? (List.of(kTransparentImage)..fillRange(41, 49, 0xFF))
              : kTransparentImage,
        );
        final reported = _captureFlutterErrors();
        final frameImage = await createTestImage();
        addTearDown(frameImage.dispose);
        final caught = Completer<Object>();
        final provider = CachedNetworkImageProvider(
          'refresh-decode',
          cacheManager: cacheManager,
          errorListener: caught.complete,
        );
        // The refreshed codec's first frame fails after the file stream has
        // finished, while an animated stale image is still playing.
        final completer = _loadWithCodecs(provider, [
          if (staleCodec == 'animated')
            _TestCodec(frameImage, frameCount: 2)
          else
            null,
          if (realCodecs) null else _TestCodec(null, failAt: 1),
        ]);
        final listener = ImageStreamListener((image, _) => image.dispose());
        completer.addListener(listener);
        addTearDown(() => completer.removeListener(listener));

        expect(await caught.future, isNotNull);
        expect(reported, isEmpty);
      });
    }

    test(
      'is removed after a refreshed file replaces a failed animation',
      () async {
        cacheManager.returnsStale(
          'refresh-after-frame-error',
          kTransparentImage,
          refreshedData: kTransparentImage,
        );
        final reported = _captureFlutterErrors();
        final frameImage = await createTestImage();
        addTearDown(frameImage.dispose);
        final errors = <Object>[];
        final provider = CachedNetworkImageProvider(
          'refresh-after-frame-error',
          cacheManager: cacheManager,
          errorListener: errors.add,
        );
        // The stale animation stops when its third frame fails, after a frame
        // timer has fired. The refreshed file is a valid image that comes later.
        final completer = _loadWithCodecs(provider, [
          _TestCodec(
            frameImage,
            frameCount: 3,
            failAt: 3,
            duration: const Duration(milliseconds: 30),
          ),
          null,
        ]);
        final refreshedShown = Completer<void>();
        var images = 0;
        final listener = ImageStreamListener((image, _) {
          image.dispose();
          // Two stale frames, then the refreshed image.
          if (++images == 3) refreshedShown.complete();
        }, onError: (_, _) {});
        completer.addListener(listener);

        await refreshedShown.future;
        expect(errors, [isA<StateError>()]);
        expect(reported, isEmpty);
        // Let the provider's deferred detach run.
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(_removeLastListener(completer, listener), true);
      },
    );

    test('that throws does not keep the completer alive', () async {
      cacheManager.throwsNotFound('throws');
      _captureFlutterErrors();
      final completer = CachedNetworkImageProvider(
        'throws',
        cacheManager: cacheManager,
        errorListener: (_) => throw StateError('listener failed'),
      ).resolve(ImageConfiguration.empty).completer!;
      final errorSeen = Completer<void>();
      final listener = ImageStreamListener(
        (image, _) => image.dispose(),
        onError: (_, _) => errorSeen.complete(),
      );
      completer.addListener(listener);
      await errorSeen.future;
      // Let the loader's eviction and the provider's deferred detach run.
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(_removeLastListener(completer, listener), true);
    });

    test('does not keep the completer alive after an empty stream', () async {
      cacheManager.returnsNothing('empty');
      final provider = CachedNetworkImageProvider(
        'empty',
        cacheManager: cacheManager,
        errorListener: (_) {},
      );
      final completer = provider.resolve(ImageConfiguration.empty).completer!;
      final listener = ImageStreamListener((image, _) => image.dispose());
      completer.addListener(listener);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Nothing loaded, so the image cache still holds its pending listener.
      imageCache.evict(provider);

      expect(_removeLastListener(completer, listener), true);
    });
  }, skip: isBrowser); // Browser loads images through <img> not Http.
}

/// Sends FlutterError reports to the returned list until the test ends.
List<FlutterErrorDetails> _captureFlutterErrors() {
  final reported = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = reported.add;
  addTearDown(() => FlutterError.onError = previous);
  return reported;
}

/// Adds a listener to [completer] and waits for its first image.
Future<ImageStreamListener> _listenForImage(
  ImageStreamCompleter completer,
) async {
  final shown = Completer<void>();
  final listener = ImageStreamListener(
    (image, _) {
      image.dispose();
      if (!shown.isCompleted) shown.complete();
    },
    onError: (error, stack) {
      if (!shown.isCompleted) shown.completeError(error, stack!);
    },
  );
  completer.addListener(listener);
  await shown.future;
  return listener;
}

/// Loads [provider] with a decoder that returns [codecs] in order. A null
/// entry decodes the downloaded bytes.
ImageStreamCompleter _loadWithCodecs(
  CachedNetworkImageProvider provider,
  List<Codec?> codecs,
) {
  var decodes = 0;
  return provider.loadImage(provider, (buffer, {getTargetSize}) async {
    final codec = codecs[decodes++];
    if (codec == null) {
      return PaintingBinding.instance.instantiateImageCodecWithSize(buffer);
    }
    buffer.dispose();
    return codec;
  });
}

/// Removes [listener] and returns whether that left [completer] without
/// listeners.
bool _removeLastListener(
  ImageStreamCompleter completer,
  ImageStreamListener listener,
) {
  var lastListenerRemoved = false;
  completer.addOnLastListenerRemovedCallback(() => lastListenerRemoved = true);
  completer.removeListener(listener);
  return lastListenerRemoved;
}

class FakeCodec implements Codec {
  @override
  void dispose() {}

  @override
  int get frameCount => throw UnimplementedError();

  @override
  Future<FrameInfo> getNextFrame() {
    throw UnimplementedError();
  }

  @override
  int get repetitionCount => throw UnimplementedError();
}

/// A looping codec whose frame number [failAt] fails, 20ms after it is
/// requested.
class _TestCodec implements Codec {
  _TestCodec(
    this._image, {
    this.frameCount = 1,
    this.failAt,
    this.duration = const Duration(milliseconds: 5),
  });

  final Image? _image;
  final int? failAt;
  final Duration duration;
  var _frames = 0;

  @override
  final int frameCount;

  @override
  int get repetitionCount => -1;

  @override
  void dispose() {}

  @override
  Future<FrameInfo> getNextFrame() async {
    if (++_frames == failAt) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      throw StateError('bad frame');
    }
    return _FakeFrameInfo(_image!.clone(), duration);
  }
}

class _FakeFrameInfo implements FrameInfo {
  _FakeFrameInfo(this.image, this.duration);

  @override
  final Image image;

  @override
  final Duration duration;
}
