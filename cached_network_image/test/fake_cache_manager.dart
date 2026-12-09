// Copyright 2020 Rene Floor. All rights reserved.
// Use of this source code is governed by a MIT-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:mocktail/mocktail.dart';

class FakeCacheManager extends Mock implements CacheManager {
  void throwsNotFound(String url) {
    when(
      () => getFileStream(
        url,
        key: any(named: 'key'),
        headers: any(named: 'headers'),
        withProgress: any(named: 'withProgress'),
      ),
    ).thenThrow(
      HttpExceptionWithStatus(
        404,
        'Invalid statusCode: 404',
        uri: Uri.parse(url),
      ),
    );
  }

  ExpectedData returns(
    String url,
    List<int> imageData, {
    Duration? delayBetweenChunks,
    FileSource source = FileSource.Online,
  }) {
    const chunkSize = 8;
    final chunks = <Uint8List>[
      for (int offset = 0; offset < imageData.length; offset += chunkSize)
        Uint8List.fromList(imageData.skip(offset).take(chunkSize).toList()),
    ];

    when(
      () => getFileStream(
        url,
        key: any(named: 'key'),
        headers: any(named: 'headers'),
        withProgress: any(named: 'withProgress'),
      ),
    ).thenAnswer(
      (_) => _createResultStream(
        url,
        chunks,
        imageData,
        delayBetweenChunks,
        source,
      ),
    );

    return ExpectedData(
      chunks: chunks.length,
      totalSize: imageData.length,
      chunkSize: chunkSize,
    );
  }

  Stream<FileResponse> _createResultStream(
    String url,
    List<Uint8List> chunks,
    List<int> imageData,
    Duration? delayBetweenChunks,
    FileSource source,
  ) async* {
    final totalSize = imageData.length;
    var downloaded = 0;
    // A disk cache hit yields the file without any download progress, like
    // CacheManager.getFileStream does for a file that has not expired.
    for (final chunk in source == FileSource.Online ? chunks : <Uint8List>[]) {
      downloaded += chunk.length;
      if (delayBetweenChunks != null) {
        await Future<void>.delayed(delayBetweenChunks);
      }
      yield DownloadProgress(url, totalSize, downloaded);
    }
    final file = MemoryFileSystem().systemTempDirectory.childFile('test.jpg');
    await file.writeAsBytes(imageData);
    yield FileInfo(
      file,
      source,
      DateTime.now().add(const Duration(days: 1)),
      url,
    );
  }
}

class FakeImageCacheManager extends Mock implements ImageCacheManager {
  ExpectedData returns(
    String url,
    List<int> imageData, {
    Duration? delayBetweenChunks,
    FileSource source = FileSource.Online,
  }) {
    const chunkSize = 8;
    final chunks = <Uint8List>[
      for (int offset = 0; offset < imageData.length; offset += chunkSize)
        Uint8List.fromList(imageData.skip(offset).take(chunkSize).toList()),
    ];

    when(
      () => getImageFile(
        url,
        key: any(named: 'key'),
        headers: any(named: 'headers'),
        withProgress: any(named: 'withProgress'),
        maxHeight: any(named: 'maxHeight'),
        maxWidth: any(named: 'maxWidth'),
      ),
    ).thenAnswer(
      (_) => _createResultStream(
        url,
        chunks,
        imageData,
        delayBetweenChunks,
        source,
      ),
    );

    return ExpectedData(
      chunks: chunks.length,
      totalSize: imageData.length,
      chunkSize: chunkSize,
    );
  }

  Stream<FileResponse> _createResultStream(
    String url,
    List<Uint8List> chunks,
    List<int> imageData,
    Duration? delayBetweenChunks,
    FileSource source,
  ) async* {
    final totalSize = imageData.length;
    var downloaded = 0;
    // A disk cache hit yields the file without any download progress, like
    // CacheManager.getFileStream does for a file that has not expired.
    for (final chunk in source == FileSource.Online ? chunks : <Uint8List>[]) {
      downloaded += chunk.length;
      if (delayBetweenChunks != null) {
        await Future<void>.delayed(delayBetweenChunks);
      }
      yield DownloadProgress(url, totalSize, downloaded);
    }
    final file = MemoryFileSystem().systemTempDirectory.childFile('test.jpg');
    await file.writeAsBytes(imageData);
    yield FileInfo(
      file,
      source,
      DateTime.now().add(const Duration(days: 1)),
      url,
    );
  }
}

class ExpectedData {
  final int chunks;
  final int totalSize;
  final int chunkSize;

  const ExpectedData({
    required this.chunks,
    required this.totalSize,
    required this.chunkSize,
  });
}
