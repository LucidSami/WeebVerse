import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../Extensions/DownloadablePlugin.dart';
import '../../../Extensions/ExtensionBridge.dart';
import '../../../Extensions/Extensions.dart';
import '../../../Logger.dart';
import '../../../NetworkClient.dart';
import '../../../Settings/KvStore.dart';
import '../../../weebverse_extension_bridge.dart';
import '../../Network.dart';
import '../../Shared/TachiyomiRepo.dart';
import '../../Shared/ZipValidation.dart';
import 'Models/CloudStreamSource.dart';

class CloudStreamExtensions extends Extension {
  @override
  String get id => 'cloudstream';

  @override
  String get name => 'CloudStream';

  @override
  String get icon =>
      "packages/weebverse_extension_bridge/assets/images/cloudstream.png";

  @override
  bool get supportsNovel => false;

  @override
  bool get supportsManga => false;

  @override
  bool get supportsMovie => true;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories => (
    CSource,
    (source) => CloudStreamSourceMethods(
      source as CSource,
      MethodChannelBridge(platform),
    ),
  );

  @override
  DownloadablePlugin plugin = CloudStreamPlugin();

  static const platform = MethodChannel('cloudstreamExtensionBridge');
  final _client = MClient.init();

  BridgeContext get _context => WeebVerseExtensionBridge.context;

  Future<Directory> _getPluginDirectory([ItemType type = ItemType.anime]) async {
    final appDir = await getApplicationDocumentsDirectory();
    final subPath = type == ItemType.movie
        ? path.join('cloudstream_plugins', 'movie')
        : 'cloudstream_plugins';
    final dir = Directory(path.join(appDir.path, subPath));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<bool> onInitialize() async {
    if (Platform.isAndroid) {
      plugin.installed.value = true; // Built-in on Android
    } else {
      plugin.installed.value = await plugin.isInstalled();
      if (!plugin.installed.value) return false;
    }

    try {
      await platform.invokeMethod('initialize');
    } catch (_) {}

    await loadPersistedPlugins();

    try {
      await BridgeChannels.init();
    } catch (_) {}
    if (_context.network != null) {
      try {
        await platform.invokeMethod(
          'initClient',
          jsonEncode({
            'dns': _context.network?.dns,
            'proxy': _context.network?.proxy,
            'userAgent': _context.network?.userAgent,
          }),
        );
      } catch (_) {
        // initClient may not be implemented on all native backends
      }
    }
    return true;
  }

  Future<void> loadPersistedPlugins() async {
    for (final dirType in const [ItemType.anime, ItemType.movie]) {
      try {
        final dir = await _getPluginDirectory(dirType);
        if (await dir.exists()) {
          final allFiles = dir.listSync().whereType<File>();
          for (final file in allFiles) {
            if (file.path.contains('.old_') ||
                file.path.contains('.bak_') ||
                file.path.endsWith('.tmp') ||
                file.path.endsWith('.pending')) {
              try {
                await file.delete();
              } catch (_) {}
            }
          }

          final files = allFiles.where(
            (f) => f.path.endsWith('.cs3') && !f.path.endsWith('.disabled'),
          );
          for (final file in files) {
            try {
              await platform.invokeMethod('loadPlugin', {'path': file.path});
              Logger.log(
                "Loaded persisted CloudStream (${dirType.name}) plugin: ${file.path}",
              );
            } catch (e) {
              Logger.log(
                "Failed to load persisted CloudStream plugin ${file.path}: $e",
              );
            }
          }
        }
      } catch (e) {
        Logger.log("Error loading persisted CloudStream (${dirType.name}) plugins: $e");
      }
    }
  }

  static String _normalizeMetaKey(String raw) =>
      raw.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').toLowerCase();

  static String normalizeCloudStreamUrl(String raw) =>
      Extension.normalizeRepoUrl(raw, allowCuttlyShortcode: true);

  static String safeFileBaseName(String name) {
    final sanitized = name.replaceAll(RegExp(r'[^a-zA-Z0-9.\-_]'), '_').trim();
    if (sanitized.isEmpty || RegExp(r'^\.+$').hasMatch(sanitized)) {
      return 'extension';
    }
    return sanitized;
  }

  static Set<String> _sourceMatchKeys(CSource s) {
    final keys = <String>{};
    void addKey(String? raw) {
      if (raw == null || raw.trim().isEmpty) return;
      final norm = _normalizeMetaKey(raw);
      if (norm.isNotEmpty) keys.add(norm);
    }

    addKey(s.id);
    addKey(s.name);
    addKey(s.internalName);
    if (s.internalName != null && s.internalName!.trim().isNotEmpty) {
      addKey(safeFileBaseName(s.internalName!));
    }
    final pUrl = s.pluginUrl;
    if (pUrl != null && pUrl.endsWith('.cs3')) {
      addKey(path.basenameWithoutExtension(pUrl));
    }
    return keys;
  }

  static bool isSourceInstalled(CSource candidate, List<CSource> installed) {
    final candKeys = _sourceMatchKeys(candidate);
    if (candKeys.isEmpty) return false;
    for (final inst in installed) {
      final instKeys = _sourceMatchKeys(inst);
      if (candKeys.any(instKeys.contains)) {
        return true;
      }
    }
    return false;
  }

  List<Source> _filterAvailable(List<Source> raw, List<Source> installed) {
    final installedCs = installed.whereType<CSource>().toList();
    return List.unmodifiable(
      raw.where((src) {
        if (src is CSource) {
          return !isSourceInstalled(src, installedCs);
        }
        return !installed.any((inst) => inst.id == src.id);
      }),
    );
  }

  static String _metaPrefix(ItemType type) =>
      type == ItemType.movie ? 'cs_meta_movie_' : 'cs_meta_';

  String? _readBucketMeta(ItemType type, String fileBase, String internalName) {
    final prefix = _metaPrefix(type);
    final normFile = _normalizeMetaKey(fileBase);
    final normInternal = _normalizeMetaKey(internalName);

    String? metaStr;
    if (normFile.isNotEmpty) {
      metaStr = getVal<String>('${prefix}file_$normFile');
    }
    if ((metaStr == null || metaStr.isEmpty) && normInternal.isNotEmpty) {
      metaStr = getVal<String>('$prefix$normInternal');
    }
    if ((metaStr == null || metaStr.isEmpty) && internalName.isNotEmpty) {
      metaStr = getVal<String>('$prefix${internalName.toLowerCase()}');
    }
    if ((metaStr == null || metaStr.isEmpty) && internalName.isNotEmpty) {
      metaStr = getVal<String>('$prefix$internalName');
    }
    return metaStr;
  }

  void _writeBucketMeta(
    ItemType type,
    String fileBase,
    String rawKeyName,
    String encodedMeta,
  ) {
    final prefix = _metaPrefix(type);
    setVal('${prefix}file_${_normalizeMetaKey(fileBase)}', encodedMeta);
    setVal('$prefix${_normalizeMetaKey(rawKeyName)}', encodedMeta);
    setVal('$prefix${rawKeyName.toLowerCase()}', encodedMeta);
    setVal('$prefix$rawKeyName', encodedMeta);
  }

  void _clearBucketMeta(ItemType type, String rawKeyName) {
    final prefix = _metaPrefix(type);
    final safeNorm = _normalizeMetaKey(_safeFileBaseName(rawKeyName));
    setVal('${prefix}file_$safeNorm', '');
    setVal('$prefix${_normalizeMetaKey(rawKeyName)}', '');
    setVal('$prefix${rawKeyName.toLowerCase()}', '');
    setVal('$prefix$rawKeyName', '');
  }

  static const Set<String> _animeOnlyTvTypes = {
    'ANIME',
    'ANIMEMOVIE',
    'OVA',
    'NSFW',
  };

  static const Set<String> _movieTvTypes = {
    'MOVIE',
    'TVSERIES',
    'ASIANDRAMA',
    'CARTOON',
    'DOCUMENTARY',
    'LIVE',
    'OTHERS',
  };

  /// Deduplicates installed CloudStream providers by `(sourcePlugin, id)` and,
  /// when a multi-provider `.cs3` (like StreamPlay) registers both Anime and
  /// Movie/TV providers inside one archive, keeps only the bucket-appropriate
  /// providers so `StreamPlay-Anime` does not duplicate `StreamPlay` under
  /// `Installed Movies & TV`.
  static List<T> filterAndDedupeProvidersForBucket<T extends Source>(
    List<T> raw,
    ItemType type,
  ) {
    final deduped = <T>[];
    final seenKeys = <String>{};
    for (final src in raw) {
      final pluginKey = (src.sourcePlugin ?? '').trim().toLowerCase();
      final idKey = (src.id ?? src.name ?? '').trim().toLowerCase();
      final key = '$pluginKey|$idKey';
      if (seenKeys.add(key)) {
        deduped.add(src);
      }
    }

    if (type != ItemType.movie && type != ItemType.anime) {
      return deduped;
    }

    final byPlugin = <String, List<T>>{};
    for (final src in deduped) {
      final pluginKey = (src.sourcePlugin ?? '').trim();
      if (pluginKey.isNotEmpty) {
        byPlugin.putIfAbsent(pluginKey, () => []).add(src);
      }
    }

    final excludedIds = <int>{};
    for (final group in byPlugin.values) {
      if (group.length <= 1) continue;

      bool hasMovieOrTvType(T s) {
        final types = (s.tvTypes ?? const <String>[])
            .map((e) => e.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toSet();
        if (types.isEmpty) return true;
        return types.any(_movieTvTypes.contains);
      }

      bool isExclusivelyAnime(T s) {
        final types = (s.tvTypes ?? const <String>[])
            .map((e) => e.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toSet();
        if (types.isEmpty) return false;
        return types.every(_animeOnlyTvTypes.contains);
      }

      bool hasAnimeType(T s) {
        final types = (s.tvTypes ?? const <String>[])
            .map((e) => e.trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toSet();
        return types.any((t) => t == 'ANIME' || t == 'ANIMEMOVIE' || t == 'OVA');
      }

      if (type == ItemType.movie) {
        final anyHasMovieOrTv = group.any((s) => !isExclusivelyAnime(s) && hasMovieOrTvType(s));
        if (anyHasMovieOrTv) {
          for (final s in group) {
            if (isExclusivelyAnime(s)) {
              excludedIds.add(identityHashCode(s));
            }
          }
        }
      } else if (type == ItemType.anime) {
        final anyHasAnime = group.any(hasAnimeType);
        if (anyHasAnime) {
          for (final s in group) {
            final types = (s.tvTypes ?? const <String>[])
                .map((e) => e.trim().toUpperCase())
                .where((e) => e.isNotEmpty)
                .toSet();
            if (types.isNotEmpty && !hasAnimeType(s)) {
              excludedIds.add(identityHashCode(s));
            }
          }
        }
      }
    }

    if (excludedIds.isEmpty) return deduped;
    return deduped
        .where((s) => !excludedIds.contains(identityHashCode(s)))
        .toList();
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    await super.fetchInstalledAnimeExtensions();
    await _fetchInstalledForType(ItemType.anime);
  }

  @override
  Future<void> fetchInstalledMovieExtensions() async {
    await super.fetchInstalledMovieExtensions();
    await _fetchInstalledForType(ItemType.movie);
  }

  Future<void> _fetchInstalledForType(ItemType type) async {
    try {
      final dynamic result = await platform.invokeMethod('getRegisteredProviders');
      if (result == null) return;

      List<dynamic> rawList;
      if (result is String) {
        if (result.isEmpty) return;
        rawList = jsonDecode(result);
      } else if (result is List) {
        rawList = result;
      } else {
        return;
      }

      final movieDir = await _getPluginDirectory(ItemType.movie);
      final normalizedMoviePrefix =
          '${path.normalize(movieDir.path)}${path.separator}';

      final List<Source> sources = [];
      for (final e in rawList) {
        final map = Map<String, dynamic>.from(e as Map);
        final pluginPath = (map['plugin'] ?? '').toString();
        final normalizedPlugin = path.normalize(pluginPath);
        final isMoviePlugin = pluginPath.isNotEmpty &&
            (normalizedPlugin == path.normalize(movieDir.path) ||
                normalizedPlugin.startsWith(normalizedMoviePrefix));
        if (type == ItemType.movie && !isMoviePlugin) continue;
        if (type == ItemType.anime && isMoviePlugin) continue;

        final internalName = (map['internalName'] ?? map['name'] ?? '').toString();
        final fileBase = pluginPath.isNotEmpty
            ? path.basenameWithoutExtension(pluginPath)
            : '';

        final metaStr = _readBucketMeta(type, fileBase, internalName);

        Map<String, dynamic>? meta;
        if (metaStr != null && metaStr.isNotEmpty) {
          try {
            meta = jsonDecode(metaStr);
          } catch (_) {}
        }

        final resolvedInternal =
            (meta?['repoInternalName']?.toString().isNotEmpty == true)
                ? meta!['repoInternalName'].toString()
                : internalName;
        final rawLang = meta?['language']?.toString() ??
            map['language']?.toString() ??
            map['lang']?.toString();

        final supportedTypes = (map['supportedTypes'] as List?)
                ?.map((t) => t.toString().toUpperCase())
                .toList() ??
            (meta?['tvTypes'] as List?)
                ?.map((t) => t.toString().toUpperCase())
                .toList();

        sources.add(CSource(
          id: (map['name'] ?? map['id'] ?? resolvedInternal).toString().toLowerCase(),
          name: map['name'] ?? resolvedInternal,
          baseUrl: map['url'] ?? map['baseUrl'] ?? '',
          lang: (rawLang == null || rawLang.trim().isEmpty) ? 'all' : rawLang,
          iconUrl: meta?['iconUrl'] ?? map['iconUrl'] ?? '',
          version: meta?['version'] ?? map['version']?.toString() ?? '1.0.0',
          versionLast: meta?['versionLast'] ?? map['versionLast']?.toString() ?? '1.0.0',
          itemType: type,
          internalName: resolvedInternal,
          pluginUrl: meta?['pluginUrl'] ?? map['plugin'] ?? '',
          repo: meta?['repo'] ?? map['repo'] ?? '',
          hasUpdate: false,
          hasSettings: map['hasSettings'] == true,
          supportsPopular: true,
          supportsLatest: true,
          tvTypes: supportedTypes,
          sourcePlugin: pluginPath,
          managerId: 'cloudstream',
        ));
      }

      final filteredSources = filterAndDedupeProvidersForBucket<CSource>(
        sources.cast<CSource>(),
        type,
      );
      state(type).installed.value = filteredSources;
      final raw = state(type).rawAvailable.value;
      if (raw.isNotEmpty) {
        state(type).available.value = _filterAvailable(raw, filteredSources);
        detectUpdates(raw, type);
      }
    } catch (e) {
      Logger.log("Error fetching installed CloudStream (${type.name}) extensions: $e");
    }
  }

  @override
  Future<void> fetchAnimeExtensions() async {
    await super.fetchAnimeExtensions();
    final allAvailable = await fetchExtensions(ItemType.anime);
    anime.available.value = _filterAvailable(
      anime.rawAvailable.value.isNotEmpty ? anime.rawAvailable.value : allAvailable,
      anime.installed.value,
    );
  }

  @override
  Future<void> fetchMovieExtensions() async {
    await super.fetchMovieExtensions();
    final allAvailable = await fetchExtensions(ItemType.movie);
    movie.available.value = _filterAvailable(
      movie.rawAvailable.value.isNotEmpty ? movie.rawAvailable.value : allAvailable,
      movie.installed.value,
    );
  }

  @override
  Stream<double> addRepo(String repoUrl, ItemType type) {
    return progressStream((_) => _addRepoImpl(repoUrl, type));
  }

  Future<void> _addRepoImpl(
    String repoUrl,
    ItemType type, {
    Set<String>? visited,
  }) async {
    final seen = visited ?? <String>{};
    var inputUrl = normalizeCloudStreamUrl(repoUrl);

    final uri = Uri.tryParse(inputUrl);
    if (uri == null || !uri.hasScheme) {
      throw Exception("Invalid repo URL");
    }
    if (!seen.add(inputUrl)) return;

    final repos = loadRepos(type);

    if (repos.any((r) => r.url == inputUrl)) {
      return;
    }

    final res = await _client
        .get(Uri.parse(inputUrl))
        .timeout(const Duration(seconds: 15));

    if (res.statusCode != 200) {
      throw Exception("Repo returned ${res.statusCode}");
    }

    final decoded = jsonDecode(res.body);

    if (decoded is Map<String, dynamic>) {
      final pluginLists = decoded["pluginLists"];

      if (pluginLists is List) {
        var addedCount = 0;
        Object? lastErr;
        for (final rawSub in pluginLists.take(10)) {
          final subRepo = rawSub?.toString().trim() ?? '';
          if (subRepo.isEmpty) continue;
          final resolvedSub = subRepo.startsWith('http://') ||
                  subRepo.startsWith('https://') ||
                  subRepo.startsWith('cloudstreamrepo://')
              ? normalizeCloudStreamUrl(subRepo)
              : Uri.parse(inputUrl).resolve(subRepo).toString();
          try {
            await _addRepoImpl(resolvedSub, type, visited: seen);
            addedCount++;
          } catch (e) {
            lastErr = e;
            Logger.log("Failed to add $resolvedSub: $e");
          }
        }
        if (pluginLists.isNotEmpty && addedCount == 0 && lastErr != null) {
          throw lastErr;
        }
        return;
      }

      throw Exception("Invalid CloudStream repository");
    }

    if (decoded is! List) {
      throw Exception("Invalid CloudStream repository");
    }

    final parsed = await compute(parseExtensions, (res.body, inputUrl, type));
    final repo = Repo(
      name: repoNameFromUrl(inputUrl),
      url: inputUrl,
      extensions: parsed.length.toString(),
    );

    final updatedRepos = [...repos, repo];
    saveRepos(updatedRepos, type);
    state(type).repos.value = updatedRepos;
    await selectRepo(repo, type);
  }

  String _safeFileBaseName(String name) => safeFileBaseName(name);

  final Map<String, Stream<double>> _installsInFlight = {};
  Future<void> _installSerialQueue = Future<void>.value();

  @override
  Stream<double> installSource(Source source) {
    final id = (source as CSource).id;

    // See the matching guard in Aniyomi/Tsundoku/IReader's installSource -
    // without this, a double-tap (or install racing an update for the same
    // source) runs two independent download+write sequences concurrently
    // against the same target file. The stream is broadcast, so a
    // concurrent caller shares the same in-flight operation and progress.
    if (id != null) {
      final inFlight = _installsInFlight[id];
      if (inFlight != null) return inFlight;
    }

    final stream = progressStream((report) async {
      // Serialize distinct CloudStream installs so shared native registries/prefs never race.
      final previous = _installSerialQueue;
      final done = Completer<void>();
      _installSerialQueue = done.future;
      try {
        await previous.catchError((_) {});
        await _installSourceImpl(source, report);
      } finally {
        if (id != null) _installsInFlight.remove(id);
        if (!done.isCompleted) done.complete();
      }
    });

    if (id != null) {
      _installsInFlight[id] = stream;
    }

    return stream;
  }

  Future<void> _installSourceImpl(
    Source source,
    void Function(double) report,
  ) async {
    final s = source as CSource;
    final type = source.itemType ?? ItemType.anime;

    final rawAvail = state(type).rawAvailable.value.whereType<CSource>();
    final sKeys = _sourceMatchKeys(s);
    CSource? repoMatch;
    for (final candidate in rawAvail) {
      if (sKeys.any(_sourceMatchKeys(candidate).contains)) {
        if (repoMatch == null ||
            compareVersions(candidate.version ?? '0', repoMatch.version ?? '0') > 0) {
          repoMatch = candidate;
        }
      }
    }
    if (repoMatch != null) {
      if (repoMatch.pluginUrl != null && repoMatch.pluginUrl!.isNotEmpty) {
        s.pluginUrl = repoMatch.pluginUrl;
      }
      s.repo = repoMatch.repo ?? s.repo;
      s.versionLast = repoMatch.versionLast ?? repoMatch.version ?? s.versionLast;
      s.version ??= repoMatch.version;
      s.iconUrl = (repoMatch.iconUrl != null && repoMatch.iconUrl!.isNotEmpty)
          ? repoMatch.iconUrl
          : s.iconUrl;
      if (repoMatch.tvTypes != null && repoMatch.tvTypes!.isNotEmpty) {
        s.tvTypes = repoMatch.tvTypes;
      }
    }

    if (s.pluginUrl == null || s.pluginUrl!.isEmpty) {
      throw Exception("Plugin URL is required for installation.");
    }

    final normalizedUrl = normalizeCloudStreamUrl(s.pluginUrl!);
    final dir = await _getPluginDirectory(type);
    final oldPluginPath = s.sourcePlugin;
    final filename = "${_safeFileBaseName(s.internalName ?? s.name ?? s.id ?? 'extension')}.cs3";
    final file = File(path.join(dir.path, filename));
    final tempFile = File(path.join(dir.path, "$filename.tmp"));
    final backupFile = File(
      path.join(
        dir.path,
        "$filename.bak_${DateTime.now().millisecondsSinceEpoch}",
      ),
    );
    final bool hadExistingFile = await file.exists();
    bool movedOldToBackup = false;

    final progressId = s.id;
    if (progressId != null) {
      state(type).installProgress[progressId] = 0.0;
    }

    try {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }

      // Download to temporary file and validate archive BEFORE disturbing an
      // existing working installation on disk/runtime.
      await downloadPackageFile(
        _client,
        normalizedUrl,
        tempFile.path,
        onProgress: (received, total) {
          if (total != null && total > 0) {
            final fraction = (received / total).clamp(0.0, 1.0);
            if (progressId != null) {
              state(type).installProgress[progressId] = fraction;
            }
            report(fraction);
          }
        },
      );
      if (progressId != null) {
        state(type).installProgress[progressId] = 1.0;
      }

      if (!await hasZipSignature(tempFile)) {
        try {
          await tempFile.delete();
        } catch (_) {}
        throw Exception("Downloaded plugin is not a valid .cs3 archive");
      }

      if (await file.exists()) {
        try {
          await platform.invokeMethod('deletePlugin', {
            'internalName': s.internalName ?? s.name ?? '',
            'path': file.path,
          });
        } catch (_) {}
        try {
          await file.rename(backupFile.path);
          movedOldToBackup = true;
        } catch (_) {
          try {
            await file.delete();
          } catch (_) {}
        }
      }

      try {
        await tempFile.rename(file.path);
      } on FileSystemException {
        await tempFile.copy(file.path);
        try {
          await tempFile.delete();
        } catch (_) {}
      }

      bool success = false;
      String? loadFailureReason;
      try {
        final dynamic res = await platform.invokeMethod(
          'loadPlugin',
          {'path': file.path, 'fromInstall': true},
        );
        success = (res is bool) ? res : true;
      } on PlatformException catch (e) {
        success = false;
        loadFailureReason = e.message ?? e.code;
      }

      if (success) {
        if (movedOldToBackup && await backupFile.exists()) {
          try {
            await backupFile.delete();
          } catch (_) {}
        }
        // Remove stale previous plugin archive if its filename changed on update.
        if (oldPluginPath != null && oldPluginPath.isNotEmpty) {
          final oldFile = File(oldPluginPath);
          if (oldFile.path != file.path && await oldFile.exists()) {
            try {
              await platform.invokeMethod('deletePlugin', {
                'internalName': s.internalName ?? s.name ?? '',
                'path': oldFile.path,
              });
            } catch (_) {}
            try {
              await oldFile.delete();
            } catch (_) {}
          }
        }
        Logger.log("Successfully loaded CloudStream plugin: ${s.name}");

        final persistedVersion = s.versionLast ?? s.version;
        final metaToSave = {
          'iconUrl': s.iconUrl,
          'language': s.lang,
          'version': persistedVersion,
          'versionLast': s.versionLast ?? persistedVersion,
          'pluginUrl': normalizedUrl,
          'repo': s.repo,
          'repoId': s.id,
          'repoInternalName': s.internalName ?? s.name,
          'repoName': s.name,
          if (s.tvTypes != null) 'tvTypes': s.tvTypes,
        };
        final encodedMeta = jsonEncode(metaToSave);
        final rawKeyName = s.internalName ?? s.name ?? '';
        final fileBaseKey = path.basenameWithoutExtension(file.path);
        _writeBucketMeta(type, fileBaseKey, rawKeyName, encodedMeta);

        if (type == ItemType.movie) {
          await fetchInstalledMovieExtensions();
        } else {
          await fetchInstalledAnimeExtensions();
        }

        // Clear stale update flags on sibling providers registered by the same .cs3 archive.
        final updatedInstalled = state(type).installed.value.cast<CSource>().toList();
        var siblingCleared = false;
        for (var i = 0; i < updatedInstalled.length; i++) {
          final inst = updatedInstalled[i];
          if (inst.sourcePlugin != null &&
              path.basenameWithoutExtension(inst.sourcePlugin!) == fileBaseKey &&
              (inst.hasUpdate == true || inst.versionLast != null)) {
            updatedInstalled[i] = inst
              ..hasUpdate = false
              ..versionLast = null;
            siblingCleared = true;
          }
        }
        if (siblingCleared) {
          state(type).installed.value = List.unmodifiable(updatedInstalled);
        }

        final raw = state(type).rawAvailable.value;
        if (raw.isNotEmpty) {
          state(type).available.value = _filterAvailable(
            raw,
            state(type).installed.value,
          );
          detectUpdates(raw, type);
        } else {
          final avail = state(type).available;
          avail.value = avail.value.where((e) => e.id != s.id).toList();
        }
      } else {
        throw Exception(
          (loadFailureReason != null && loadFailureReason.trim().isNotEmpty)
              ? loadFailureReason
              : "Bridge failed to load plugin",
        );
      }
    } catch (e) {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      if (movedOldToBackup && await backupFile.exists()) {
        try {
          if (await file.exists()) {
            await file.delete();
          }
          await backupFile.rename(file.path);
          await platform.invokeMethod('loadPlugin', {'path': file.path});
        } catch (_) {}
      } else if (!hadExistingFile && await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
      Logger.log("Error installing CloudStream source ${s.name}: $e");
      rethrow;
    } finally {
      if (progressId != null) {
        state(type).installProgress.remove(progressId);
      }
    }
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as CSource;
    final type = source.itemType ?? ItemType.anime;

    try {
      final dir = await _getPluginDirectory(type);
      final rawName = s.internalName ?? s.name ?? s.id ?? '';
      final expectedNames = <String>{
        _safeFileBaseName(rawName).toLowerCase(),
        rawName.replaceAll(RegExp(r'[\\/]'), '_').trim().toLowerCase(),
        if (s.name != null && s.name!.isNotEmpty)
          _safeFileBaseName(s.name!).toLowerCase(),
        if (s.pluginUrl != null && s.pluginUrl!.endsWith('.cs3'))
          path.basenameWithoutExtension(s.pluginUrl!).toLowerCase(),
        if (s.sourcePlugin != null && s.sourcePlugin!.isNotEmpty)
          path.basenameWithoutExtension(s.sourcePlugin!).toLowerCase(),
      }..removeWhere((n) => n.isEmpty);

      String? matchedFilePath;
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is! File) continue;
          final baseName = path.basenameWithoutExtension(entity.path).toLowerCase();
          if (expectedNames.contains(baseName)) {
            matchedFilePath = entity.path;
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }

      try {
        await platform.invokeMethod('deletePlugin', {
          'internalName': s.internalName ?? s.name ?? '',
          if (matchedFilePath != null) 'path': matchedFilePath,
        });
      } catch (_) {}

      final rawKeyName = s.internalName ?? s.name ?? '';
      try {
        _clearBucketMeta(type, rawKeyName);
      } catch (_) {}

      if (type == ItemType.movie) {
        await fetchInstalledMovieExtensions();
      } else {
        await fetchInstalledAnimeExtensions();
      }

      final raw = state(type).rawAvailable.value;
      state(type).available.value = _filterAvailable(
        raw,
        state(type).installed.value,
      );

      detectUpdates(raw, type);
    } catch (e) {
      Logger.log("Error uninstalling CloudStream source: $e");
    }
  }

  @override
  Stream<double> updateSource(Source source) => installSource(source);

  @override
  Set<String> schemes = {"cloudstreamrepo"};

  @override
  Future<void> handleSchemes(Uri uri) async {
    await handleSchemeForType(uri, ItemType.anime);
  }

  @override
  Future<void> handleSchemeForType(Uri uri, ItemType type) async {
    final urlWithoutScheme = uri.toString().replaceFirst(
      'cloudstreamrepo://',
      '',
    );

    await addRepo(
      normalizeCloudStreamUrl(urlWithoutScheme),
      type,
    ).drain<void>();
  }

  @override
  Future<List<Source>> fetchRepo(Repo repo, ItemType type) async {
    return _fetchRepoUrl(repo.url, repo, type);
  }

  Future<List<Source>> _fetchRepoUrl(
    String indexUrl,
    Repo repo,
    ItemType type, {
    Set<String>? visited,
  }) async {
    final seen = visited ?? <String>{};
    if (!seen.add(indexUrl)) return const [];

    final res = await _client
        .get(Uri.parse(indexUrl))
        .timeout(const Duration(seconds: 15));

    if (res.statusCode != 200) return const [];

    final trimmed = res.body.trimLeft();
    if (trimmed.startsWith('{')) {
      final decoded = jsonDecode(res.body);
      if (decoded is Map<String, dynamic> && decoded['pluginLists'] is List) {
        final collected = <Source>[];
        for (final rawSub in decoded['pluginLists'] as List) {
          final subStr = rawSub?.toString().trim() ?? '';
          if (subStr.isEmpty) continue;
          final resolved = subStr.startsWith('http://') ||
                  subStr.startsWith('https://') ||
                  subStr.startsWith('cloudstreamrepo://')
              ? normalizeCloudStreamUrl(subStr)
              : Uri.parse(indexUrl).resolve(subStr).toString();
          try {
            collected.addAll(
              await _fetchRepoUrl(resolved, repo, type, visited: seen),
            );
          } catch (_) {}
        }
        await updateRepoExtensionCount(repo, type, collected.length);
        return collected;
      }
      return const [];
    }

    final extensions = await compute(parseExtensions, (
      res.body,
      indexUrl,
      type,
    ));
    await updateRepoExtensionCount(repo, type, extensions.length);
    return extensions;
  }

  @override
  void detectUpdates(List<Source> available, ItemType type) {
    final installed = state(type).installed.value.cast<CSource>().toList();
    final availableList = available.cast<CSource>().toList();

    final repoMap = <String, CSource>{};
    for (final s in availableList) {
      for (final k in _sourceMatchKeys(s)) {
        final existing = repoMap[k];
        if (existing == null ||
            compareVersions(s.version ?? "0", existing.version ?? "0") > 0) {
          repoMap[k] = s;
        }
      }
    }

    var changed = false;

    for (var i = 0; i < installed.length; i++) {
      final inst = installed[i];
      CSource? repo;
      for (final k in _sourceMatchKeys(inst)) {
        final candidate = repoMap[k];
        if (candidate != null &&
            (repo == null ||
                compareVersions(candidate.version ?? "0", repo.version ?? "0") > 0)) {
          repo = candidate;
        }
      }

      if (repo == null) continue;

      if (compareVersions(repo.version ?? "0", inst.version ?? "0") > 0) {
        installed[i] = inst
          ..hasUpdate = true
          ..pluginUrl = repo.pluginUrl
          ..versionLast = repo.version;
        changed = true;
      } else if (inst.hasUpdate == true || inst.versionLast != null) {
        installed[i] = inst
          ..hasUpdate = false
          ..versionLast = null;
        changed = true;
      }
      if (repo.iconUrl != null && repo.iconUrl!.isNotEmpty && repo.iconUrl != inst.iconUrl) {
        installed[i] = inst..iconUrl = repo.iconUrl;
        changed = true;
      }
    }

    if (changed) {
      state(type).installed.value = List.unmodifiable(installed);
    }
  }

  static List<Source> parseExtensions(
    (String body, String repoUrl, ItemType itemType) args,
  ) {
    final (body, repoUrl, itemType) = args;

    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];

    final results = <Source>[];
    for (final e in decoded) {
      if (e is! Map) continue;
      final json = Map<String, dynamic>.from(e);

      // status == 0 means PROVIDER_STATUS_DOWN / disabled in CloudStream repos
      final rawStatus = json['status'];
      final statusInt = rawStatus is int
          ? rawStatus
          : int.tryParse(rawStatus?.toString() ?? '');
      if (statusInt == 0) continue;

      final rawPluginUrl =
          (json['url'] ?? json['downloadUrl'] ?? json['pluginUrl'])?.toString().trim();
      if (rawPluginUrl == null || rawPluginUrl.isEmpty) continue;

      final rawLang = json['language']?.toString().trim();
      final tvTypes = (json['tvTypes'] as List?)
          ?.map((t) => t.toString().toUpperCase())
          .toList();
      final isNsfw = json['isNsfw'] == true ||
          (tvTypes?.contains('NSFW') ?? false);
      final internal = (json['internalName'] ?? json['name'] ?? '').toString();
      final displayName = (json['name'] ?? json['internalName'] ?? '').toString();

      results.add(CSource(
        id: (internal.isNotEmpty ? internal : displayName).toLowerCase(),
        name: displayName,
        baseUrl: rawPluginUrl,
        lang: (rawLang == null || rawLang.isEmpty) ? 'all' : rawLang,
        iconUrl: json['iconUrl']?.toString(),
        isNsfw: isNsfw,
        version: json['version']?.toString(),
        versionLast: json['version']?.toString(),
        itemType: itemType,
        tvTypes: tvTypes,
        repo: repoUrl,
        internalName: internal,
        pluginUrl: rawPluginUrl,
        managerId: 'cloudstream',
      ));
    }
    return List<Source>.unmodifiable(results);
  }
}

class CloudStreamPlugin extends DownloadablePlugin {
  @override
  String get name => "cloudStreamAndroid";

  @override
  String get fileName => "cloudStreamAndroid-plugin.apk";
}
