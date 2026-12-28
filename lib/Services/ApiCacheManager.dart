import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../Preferences/PrefManager.dart';

class CacheEntry {
  final dynamic data;
  final int expiryTime;

  CacheEntry({required this.data, required this.expiryTime});

  bool get isExpired => DateTime.now().millisecondsSinceEpoch > expiryTime;
}

class ApiCacheManager {
  static final ApiCacheManager instance = ApiCacheManager._internal();
  factory ApiCacheManager() => instance;
  ApiCacheManager._internal();

  static const int _maxMemoryEntries = 150;
  final Map<String, CacheEntry> _memoryCache = {};

  void _putMemory(String key, CacheEntry entry) {
    _memoryCache.remove(key);
    _memoryCache[key] = entry;
    while (_memoryCache.length > _maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  /// Retrieves cached data if still valid, checking memory first then persistent disk.
  T? get<T>(String key) {
    // 1. Check memory cache
    final memEntry = _memoryCache[key];
    if (memEntry != null) {
      if (!memEntry.isExpired) {
        return memEntry.data as T?;
      } else {
        _memoryCache.remove(key);
      }
    }

    // 2. Check disk cache
    try {
      final jsonStr = loadCustomData<String>('api_cache_$key');
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final decoded = jsonDecode(jsonStr);
        final expiry = decoded['expiry'] as int? ?? 0;
        if (DateTime.now().millisecondsSinceEpoch <= expiry) {
          final data = decoded['data'];
          _putMemory(key, CacheEntry(data: data, expiryTime: expiry));
          return data as T?;
        } else {
          removeCustomData('api_cache_$key');
        }
      }
    } catch (e) {
      debugPrint("ApiCacheManager load error for $key: $e");
    }

    return null;
  }

  /// Returns the remaining TTL for [key] if a valid unexpired entry exists.
  Duration? remainingTtl(String key) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final memEntry = _memoryCache[key];
    if (memEntry != null && !memEntry.isExpired) {
      final rem = memEntry.expiryTime - now;
      return rem > 0 ? Duration(milliseconds: rem) : null;
    }
    try {
      final jsonStr = loadCustomData<String>('api_cache_$key');
      if (jsonStr != null && jsonStr.isNotEmpty) {
        final decoded = jsonDecode(jsonStr);
        final expiry = decoded['expiry'] as int? ?? 0;
        final rem = expiry - now;
        return rem > 0 ? Duration(milliseconds: rem) : null;
      }
    } catch (_) {}
    return null;
  }

  /// Stores data in both memory and persistent disk with the given TTL.
  ///
  /// Normalizes JSON-encodable payloads before putting them into memory so
  /// in-session memory hits match disk-decoded `Map<String, dynamic>` shapes
  /// (for example `MediaMapWrapper.toJson()` containing nested model objects)
  /// instead of throwing cast errors inside `fromJson`.
  void set(String key, dynamic data, {Duration ttl = const Duration(minutes: 15)}) {
    if (data == null) return;
    final expiry = DateTime.now().add(ttl).millisecondsSinceEpoch;
    try {
      final encodedData = jsonEncode(data);
      final normalizedData = jsonDecode(encodedData);
      _putMemory(key, CacheEntry(data: normalizedData, expiryTime: expiry));
      saveCustomData('api_cache_$key', '{"expiry":$expiry,"data":$encodedData}');
    } catch (e) {
      debugPrint("ApiCacheManager save error for $key: $e");
      _putMemory(key, CacheEntry(data: data, expiryTime: expiry));
    }
  }

  /// Removes cached data by key.
  void invalidate(String key) {
    _memoryCache.remove(key);
    try {
      removeCustomData('api_cache_$key');
    } catch (_) {}
  }

  /// Removes all cached entries whose key starts with [prefix].
  void invalidatePrefix(String prefix) {
    _memoryCache.removeWhere((key, _) => key.startsWith(prefix));
    try {
      final cachePrefix = 'api_cache_$prefix';
      final matchingKeys = PrefManager.cache.keys
          .where((k) => k.startsWith(cachePrefix))
          .toList();
      for (final fullKey in matchingKeys) {
        removeCustomData(fullKey);
      }
    } catch (_) {}
  }

  /// Clears all memory and persistent API cache entries.
  void clear() {
    _memoryCache.clear();
    invalidatePrefix('');
  }
}
