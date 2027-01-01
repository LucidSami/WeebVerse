import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class VideoCacheManager {
  static final VideoCacheManager _instance = VideoCacheManager._internal();
  factory VideoCacheManager() => _instance;
  VideoCacheManager._internal();

  static const _exoCacheChannel = MethodChannel('weebverse/exo_cache');

  // 2 GB limit matching Saikou LeastRecentlyUsedCacheEvictor(2147483648L)
  static const int maxCacheSizeBytes = 2147483648; 
  static const int targetTrimSizeBytes = 1610612736; // 1.5 GB target after trim

  String? _cacheDirPath;
  int _sessionCounter = 0;

  Future<String> getCacheDirPath() async {
    if (_cacheDirPath != null) return _cacheDirPath!;
    final tempDir = await getTemporaryDirectory();
    final cacheDir = Directory('${tempDir.path}/videocache');
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    _cacheDirPath = cacheDir.path;
    // Perform LRU eviction check asynchronously
    _evictOldestIfNeeded(cacheDir);
    return _cacheDirPath!;
  }

  /// Creates an isolated per-session directory under `<tempDir>/videocache` so
  /// switching episodes deletes only the old episode's cache with zero race.
  Future<String> createSessionCacheDir() async {
    final base = await getCacheDirPath();
    final id = '${DateTime.now().microsecondsSinceEpoch}_${++_sessionCounter}';
    final dir = Directory('$base/session_$id');
    await dir.create(recursive: true);
    return dir.path;
  }

  /// Deletes a single MPV session directory safely without affecting other players.
  /// Retries past media_kit's 5s Windows `mpv_terminate_destroy` delay when needed.
  Future<void> clearSessionCache(String? sessionDirPath) async {
    if (sessionDirPath == null || sessionDirPath.isEmpty) return;
    final dir = Directory(sessionDirPath);
    final maxAttempts = Platform.isWindows ? 6 : 2;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
        return;
      } catch (e) {
        if (attempt + 1 < maxAttempts) {
          final delayMs = Platform.isWindows ? (500 + attempt * 500) : 250;
          await Future.delayed(Duration(milliseconds: delayMs));
          continue;
        }
        debugPrint('Error clearing MPV session cache ($sessionDirPath): $e');
        return;
      }
    }
  }

  /// Returns available bytes safe for disk prefetching on Android (keeps >=512 MB free),
  /// or `null` when unavailable on other platforms.
  Future<int?> getAvailableDiskBytes() async {
    if (!Platform.isAndroid) return null;
    try {
      final bytes = await _exoCacheChannel.invokeMethod<num>('getAvailableDiskBytes');
      return bytes?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Cold-start cleanup for leftover disk cache files after crashes/SIGKILL.
  /// Never touches `<tempDir>/weebverse_torrent`.
  Future<void> purgeMpvCacheOnStartup() async {
    await clearMpvTempCache();
  }

  Future<int> getCacheSizeBytes() async {
    try {
      final path = await getCacheDirPath();
      final dir = Directory(path);
      if (!await dir.exists()) return 0;
      int totalSize = 0;
      await for (final file in dir.list(recursive: true, followLinks: false)) {
        if (file is File) {
          totalSize += await file.length();
        }
      }
      if (Platform.isAndroid) {
        try {
          final exoSize = await _exoCacheChannel.invokeMethod<int>('getCacheSize');
          if (exoSize != null && exoSize > 0) {
            totalSize += exoSize;
          }
        } catch (_) {}
      }
      return totalSize;
    } catch (e) {
      debugPrint('Error computing video cache size: $e');
      return 0;
    }
  }

  Future<String> getFormattedCacheSize() async {
    final bytes = await getCacheSizeBytes();
    if (bytes <= 0) return '0.0 MB / 2.0 GB';
    final mb = bytes / (1024 * 1024);
    if (mb < 1024) {
      return '${mb.toStringAsFixed(1)} MB / 2.0 GB';
    } else {
      final gb = mb / 1024;
      return '${gb.toStringAsFixed(2)} GB / 2.0 GB';
    }
  }

  Future<void> clearMpvTempCache() async {
    try {
      final path = await getCacheDirPath();
      final dir = Directory(path);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('Error clearing MPV video cache: $e');
    }
  }

  Future<void> clearCache() async {
    await clearMpvTempCache();
    if (Platform.isAndroid) {
      try {
        await _exoCacheChannel.invokeMethod('clearCache');
      } catch (e) {
        debugPrint('Error clearing ExoPlayer video cache: $e');
      }
    }
  }

  Future<void> _evictOldestIfNeeded(Directory dir) async {
    try {
      final entities = <File>[];
      int totalSize = 0;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          totalSize += await entity.length();
          entities.add(entity);
        }
      }

      if (totalSize > maxCacheSizeBytes) {
        // Sort files by last modified time ascending (oldest first) - LRU
        entities.sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));

        for (final file in entities) {
          if (totalSize <= targetTrimSizeBytes) break;
          final len = await file.length();
          try {
            await file.delete();
            totalSize -= len;
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('LRU cache eviction error: $e');
    }
  }
}
