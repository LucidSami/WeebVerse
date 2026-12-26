import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../../../Engines/JavaEngine/Bridge/JniBridge.dart';
import '../../../Engines/JavaEngine/Bridge/JavaBridgeFactory.dart';
import '../../../Engines/JavaEngine/Bridge/SidecarBridge.dart';
import '../../../Engines/JavaEngine/JavaBridgeServer.dart';
import '../../../ExtensionBridge.dart';
import '../../../Extensions/DownloadablePlugin.dart';
import '../../../Extensions/ExtensionBridge.dart';
import '../../../Extensions/ExtensionSettings.dart';
import '../../../Extensions/Extensions.dart';
import '../../../Extensions/SourceMethods.dart';
import '../../../Logger.dart';
import '../../../Models/Source.dart';
import '../../../NetworkClient.dart';
import '../../../Settings/KvStore.dart';
import '../../Network.dart';
import '../../Shared/TachiyomiRepo.dart';
import '../../Shared/ZipValidation.dart';
import '../CloudStreamSourceMethods.dart';
import '../CloudStreamAndroid/CloudStreamExtensions.dart'
    show CloudStreamExtensions;
import 'Models/Source.dart';

class CloudStreamDesktopExtensions extends Extension {
  @override
  String get name => 'CloudStream (Desktop)';

  @override
  String get id => 'cloudstream_desktop';

  @override
  String get icon =>
      "packages/weebverse_extension_bridge/assets/images/cloudstream.png";

  @override
  bool get supportsManga => false;

  @override
  bool get supportsNovel => false;

  @override
  bool get supportsMovie => true;

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories => (
    CdSource,
    (source) =>
        CloudStreamSourceMethods(source as CdSource, JniExtensionBridge(jni)),
  );

  @override
  DownloadablePlugin plugin = CloudStreamDesktopPlugin();

  final JavaBridge jni = createJavaBridge();

  final _client = MClient.init();

  BridgeContext get _context => WeebVerseExtensionBridge.context;

  @override
  Future<bool> onInitialize() async {
    plugin.installed.value = await plugin.isInstalled();
    if (!plugin.installed.value) return false;

    unawaited(plugin.autoUpdate());

    final filePath = await plugin.getPath();

    await BridgeChannels.init();

    await JavaBridgeServer.ensureSharedStarted();

    if (jni is SidecarBridge) {
      (jni as SidecarBridge).onProcessExit = resetInitialization;
    }

    await jni.init(pluginJarPath: filePath);

    var file = await _context.getDirectory(subPath: 'bridge/cloudStream');

    await jni.call<void>("initializeDesktop", {"path": file!.path});

    if (_context.network != null) {
      await jni.call<void>("initClient", {
        "data": jsonEncode({
          "dns": _context.network?.dns,
          "proxy": _context.network?.proxy,
          "userAgent": _context.network?.userAgent,
        }),
      });
    }

    return true;
  }

  String _dirSubPath(ItemType type) => type == ItemType.movie
      ? 'bridge/cloudStream/extensions/Movie'
      : 'bridge/cloudStream/extensions/Anime';

  static String _normalizeMetaKey(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '_');

  static Set<String> _sourceMatchKeys(CdSource s) {
    final keys = <String>{};
    void addRaw(String? raw) {
      if (raw == null) return;
      final t = raw.trim().toLowerCase();
      if (t.isNotEmpty) keys.add(t);
      final compact = t.replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (compact.isNotEmpty) keys.add(compact);
    }

    addRaw(s.id);
    addRaw(s.name);
    addRaw(s.internalName);
    if (s.sourcePlugin != null && s.sourcePlugin!.isNotEmpty) {
      addRaw(path.basenameWithoutExtension(s.sourcePlugin!));
    }
    return keys;
  }

  static bool _isSourceInstalled(CdSource candidate, List<CdSource> installed) {
    final candKeys = _sourceMatchKeys(candidate);
    if (candKeys.isEmpty) return false;
    for (final inst in installed) {
      final instKeys = _sourceMatchKeys(inst);
      if (candKeys.any(instKeys.contains)) return true;
    }
    return false;
  }

  static String _metaPrefix(ItemType type) =>
      type == ItemType.movie ? 'cs_desktop_meta_movie_' : 'cs_desktop_meta_';

  String? _readBucketMeta(ItemType type, String fileBase, String internalName) {
    final prefix = _metaPrefix(type);
    final keys = <String>[
      if (fileBase.isNotEmpty) '$prefix${_normalizeMetaKey(fileBase)}',
      if (internalName.isNotEmpty) '$prefix${_normalizeMetaKey(internalName)}',
    ];
    for (final key in keys) {
      final v = getVal<String>(key, defaultValue: null);
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  void _writeBucketMeta(
    ItemType type,
    String fileBase,
    String internalName,
    String encodedJson,
  ) {
    final prefix = _metaPrefix(type);
    if (fileBase.isNotEmpty) {
      setVal('$prefix${_normalizeMetaKey(fileBase)}', encodedJson);
    }
    if (internalName.isNotEmpty) {
      setVal('$prefix${_normalizeMetaKey(internalName)}', encodedJson);
    }
  }

  void _clearBucketMeta(ItemType type, Iterable<String?> candidates) {
    final prefix = _metaPrefix(type);
    for (final raw in candidates) {
      if (raw == null || raw.trim().isEmpty) continue;
      setVal('$prefix${_normalizeMetaKey(raw)}', '');
    }
  }

  @override
  List<Source> filterAvailableSources(
    List<Source> raw,
    List<Source> installed,
  ) {
    final installedCs = installed.whereType<CdSource>().toList();
    return List<Source>.unmodifiable(
      raw.where((e) {
        if (e is CdSource) return !_isSourceInstalled(e, installedCs);
        return !installed.any((i) => i.id == e.id);
      }),
    );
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
      final dir = await WeebVerseExtensionBridge.context.getDirectory(
        subPath: _dirSubPath(type),
        useSystemPath: false,
        useCustomPath: true,
      );
      final method = type == ItemType.movie
          ? "getInstalledMovieExtensions"
          : "getInstalledAnimeExtensions";
      final result = await jni.call<List<Map<String, dynamic>>>(
        method,
        {"path": dir!.path},
      );

      final parsed = result
          .map((e) {
            final map = Map<String, dynamic>.from(e);
            map['itemType'] = type.index;
            final sourcePlugin = map['sourcePlugin']?.toString() ?? '';
            final fileBase = sourcePlugin.isNotEmpty
                ? path.basenameWithoutExtension(sourcePlugin)
                : '';
            final internalName =
                map['internalName']?.toString() ?? map['name']?.toString() ?? '';
            final metaStr = _readBucketMeta(type, fileBase, internalName);
            if (metaStr != null && metaStr.isNotEmpty) {
              try {
                final meta = jsonDecode(metaStr) as Map<String, dynamic>;
                if ((map['iconUrl'] == null ||
                        map['iconUrl'].toString().isEmpty) &&
                    meta['iconUrl'] != null) {
                  map['iconUrl'] = meta['iconUrl'];
                }
                if (meta['repo'] != null) map['repo'] = meta['repo'];
                if (meta['pluginUrl'] != null) {
                  map['pluginUrl'] = meta['pluginUrl'];
                }
                if (meta['versionLast'] != null) {
                  map['versionLast'] = meta['versionLast'];
                }
                final existingTypes = (map['tvTypes'] as List?)
                        ?.map((t) => t.toString())
                        .toList() ??
                    <String>[];
                final metaTypes = (meta['tvTypes'] as List?)
                        ?.map((t) => t.toString())
                        .toList() ??
                    <String>[];
                if (existingTypes.isEmpty && metaTypes.isNotEmpty) {
                  map['tvTypes'] = metaTypes;
                } else if (metaTypes.isNotEmpty) {
                  map['tvTypes'] = {...existingTypes, ...metaTypes}.toList();
                }
              } catch (_) {}
            }
            return CdSource.fromJson(map);
          })
          .toList(growable: false);
      state(type).installed.value =
          CloudStreamExtensions.filterAndDedupeProvidersForBucket<CdSource>(
            parsed,
            type,
          );
      reconcileInstalledWithAvailable(type);
    } catch (e) {
      Logger.log(
        "Error fetching installed CloudStream Desktop (${type.name}) extensions: $e",
      );
    }
  }

  @override
  Future<void> fetchAnimeExtensions() async {
    await super.fetchAnimeExtensions();
    anime.available.value = await fetchExtensions(ItemType.anime);
  }

  @override
  Future<void> fetchMovieExtensions() async {
    await super.fetchMovieExtensions();
    movie.available.value = await fetchExtensions(ItemType.movie);
  }

  @override
  Stream<double> addRepo(String repoUrl, ItemType type) {
    return progressStream((_) => _addRepoImpl(repoUrl, type));
  }

  Future<void> _addRepoImpl(String repoUrl, ItemType type) async {
    final inputUrl = Extension.normalizeRepoUrl(
      repoUrl,
      allowCuttlyShortcode: true,
    );

    final uri = Uri.tryParse(inputUrl);
    if (uri == null || !uri.hasScheme) {
      throw Exception("Invalid repo URL");
    }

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
        for (final rawSub in pluginLists) {
          final subRepo = rawSub?.toString().trim() ?? '';
          if (subRepo.isEmpty) continue;
          final resolvedSub = subRepo.startsWith('http://') ||
                  subRepo.startsWith('https://') ||
                  subRepo.startsWith('cloudstreamrepo://')
              ? Extension.normalizeRepoUrl(subRepo)
              : Extension.normalizeRepoUrl(Uri.parse(inputUrl).resolve(subRepo).toString());
          try {
            await _addRepoImpl(resolvedSub, type);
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

    final parsed = await compute(_parseExtensions, (res.body, inputUrl, type));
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

  String _safeFileBaseName(String name) {
    final sanitized = name.replaceAll(RegExp(r'[^a-zA-Z0-9.\-_]'), '_').trim();
    if (sanitized.isEmpty || RegExp(r'^\.+$').hasMatch(sanitized)) {
      return 'extension';
    }
    return sanitized;
  }

  // ExtensionLoader.desktop.kt (runtimeManager) dex2jar-converts each
  // downloaded .cs3/.jar into `<extensionsDir>/jar/<basename>.jar` and only
  // reconverts it when the source file's mtime is newer than that cached
  // copy's. Filesystem mtimes aren't reliably monotonic/fine-grained enough
  // across a fast delete+redownload (same second, or a filesystem with
  // coarse mtime resolution), so an update can silently keep serving the
  // old cached jar - and with it the old, already-loaded plugin class -
  // until something eventually pushes the mtime comparison over. Deleting
  // the cached copy here removes the mtime bet entirely: the native loader
  // always sees `!jarFile.exists()` and rebuilds from the freshly written
  // source file.
  Future<void> _deleteCachedJar(File sourceFile) async {
    final cached = File(
      path.join(
        sourceFile.parent.path,
        'jar',
        "${path.basenameWithoutExtension(sourceFile.path)}.jar",
      ),
    );
    if (await cached.exists()) {
      try {
        await cached.delete();
      } catch (e) {
        Logger.log("Failed to delete cached plugin jar: $e");
      }
    }
  }

  final Map<String, Stream<double>> _installsInFlight = {};

  @override
  Stream<double> installSource(Source source) {
    final id = (source as CdSource).id;

    // See the matching guard in the other backends' installSource -
    // without this, a double-tap (or install racing an update for the same
    // source) runs two independent download+write sequences concurrently
    // against the same target file. The stream is broadcast, so a
    // concurrent caller shares the same in-flight operation and progress.
    if (id != null) {
      final inFlight = _installsInFlight[id];
      if (inFlight != null) return inFlight;
    }

    final stream = progressStream((report) async {
      try {
        await _installSourceImpl(source, report);
      } finally {
        if (id != null) _installsInFlight.remove(id);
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
    final s = source as CdSource;
    final type = source.itemType!;

    final rawAvail = state(type).rawAvailable.value.whereType<CdSource>();
    final sKeys = _sourceMatchKeys(s);
    CdSource? repoMatch;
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

    final rawPluginUrl = s.pluginUrl;
    if (rawPluginUrl == null || rawPluginUrl.isEmpty) {
      throw Exception("Plugin URL missing");
    }
    final oldPluginPath = s.sourcePlugin;
    final pluginUrl = Extension.normalizeRepoUrl(
      rawPluginUrl,
      allowCuttlyShortcode: true,
    );

    final dir = await WeebVerseExtensionBridge.context.getDirectory(
      subPath: _dirSubPath(type),
      useSystemPath: false,
      useCustomPath: true,
    );

    final rawExt = path.extension(Uri.parse(pluginUrl).path).toLowerCase();
    final suffix = (rawExt == '.jar' || rawExt == '.cs3') ? rawExt : '.cs3';
    final rawKeyName = s.internalName ?? s.name ?? s.id ?? 'extension';
    final fileBaseKey = _safeFileBaseName(rawKeyName);
    final file = File(path.join(dir!.path, '$fileBaseKey$suffix'));
    final tempFile = File(path.join(dir.path, '$fileBaseKey$suffix.tmp'));
    final backupFile = File(path.join(dir.path, '$fileBaseKey$suffix.bak'));
    var movedOldToBackup = false;

    final progressId = s.id;
    if (progressId != null) {
      state(type).installProgress[progressId] = 0.0;
    }

    try {
      await downloadPackageFile(
        _client,
        pluginUrl,
        tempFile.path,
        onProgress: (received, total) {
          if (total != null && total > 0) {
            final fraction = received / total;
            if (progressId != null) {
              state(type).installProgress[progressId] = fraction;
            }
            report(fraction);
          }
        },
      );

      if (!await hasZipSignature(tempFile)) {
        throw Exception('Downloaded plugin is not a valid archive');
      }

      if (await file.exists()) {
        if (await backupFile.exists()) await backupFile.delete();
        await file.rename(backupFile.path);
        movedOldToBackup = true;
      }
      await tempFile.rename(file.path);

      if (movedOldToBackup && await backupFile.exists()) {
        try {
          await backupFile.delete();
        } catch (_) {}
      }

      await _deleteCachedJar(file);
      if (oldPluginPath != null && oldPluginPath.isNotEmpty) {
        final oldFile = File(oldPluginPath);
        if (oldFile.path != file.path && await oldFile.exists()) {
          try {
            await _deleteCachedJar(oldFile);
            await oldFile.delete();
          } catch (_) {}
        }
      }

      final persistedVersion = s.versionLast ?? s.version;
      final encodedMeta = jsonEncode({
        'iconUrl': s.iconUrl,
        'repo': s.repo,
        'pluginUrl': pluginUrl,
        'version': persistedVersion,
        'versionLast': s.versionLast ?? persistedVersion,
        if (s.tvTypes != null && s.tvTypes!.isNotEmpty) 'tvTypes': s.tvTypes,
      });
      _writeBucketMeta(type, fileBaseKey, rawKeyName, encodedMeta);

      final avail = state(type).available;
      final installedKeys = _sourceMatchKeys(s);
      avail.value = List.unmodifiable(
        avail.value.where((e) {
          if (e is CdSource) {
            return !installedKeys.any(_sourceMatchKeys(e).contains);
          }
          return e.id != s.id;
        }),
      );

      switch (s.itemType) {
        case ItemType.anime:
          await fetchInstalledAnimeExtensions();
          break;
        case ItemType.movie:
          await fetchInstalledMovieExtensions();
          break;
        default:
          throw Exception('Unsupported item type: ${source.itemType}');
      }
      final raw = state(type).rawAvailable.value;
      detectUpdates(raw, type);
    } catch (e) {
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
      if (movedOldToBackup && await backupFile.exists()) {
        try {
          if (await file.exists()) await file.delete();
          await backupFile.rename(file.path);
        } catch (_) {}
      }
      rethrow;
    } finally {
      if (progressId != null) {
        state(type).installProgress.remove(progressId);
      }
    }
  }

  @override
  void dispose() async {
    super.dispose();
    jni.dispose();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as CdSource;
    final type = source.itemType!;

    final dir = await WeebVerseExtensionBridge.context.getDirectory(
      subPath: _dirSubPath(type),
      useSystemPath: false,
      useCustomPath: true,
    );

    File? pluginFile;
    if (s.sourcePlugin != null && s.sourcePlugin!.isNotEmpty) {
      final direct = File(s.sourcePlugin!);
      if (await direct.exists()) {
        pluginFile = direct;
      }
    }

    final candidateBaseNames = <String>{
      if (s.internalName != null && s.internalName!.isNotEmpty)
        _safeFileBaseName(s.internalName!).toLowerCase(),
      if (s.name != null && s.name!.isNotEmpty)
        _safeFileBaseName(s.name!).toLowerCase(),
      if (s.id != null && s.id!.isNotEmpty)
        _safeFileBaseName(s.id!).toLowerCase(),
    };

    if (pluginFile == null) {
      await for (final entity in dir!.list()) {
        if (entity is! File) continue;
        var baseName = path.basenameWithoutExtension(entity.path);
        if (candidateBaseNames.contains(baseName.toLowerCase())) {
          pluginFile = entity;
          break;
        }
      }
    }

    if (pluginFile != null) {
      await _deleteCachedJar(pluginFile);
      await pluginFile.delete();
      Logger.log("Deleted private extension: ${s.name}");
    } else {
      Logger.log("Private extension file not found: ${s.name}");
    }

    _clearBucketMeta(type, [
      if (pluginFile != null) path.basenameWithoutExtension(pluginFile.path),
      s.internalName,
      s.name,
      s.id,
    ]);

    switch (type) {
      case ItemType.anime:
        await fetchInstalledAnimeExtensions();
        break;
      case ItemType.movie:
        await fetchInstalledMovieExtensions();
        break;
      default:
        throw Exception("Unsupported item type: $type");
    }

    final raw = state(type).rawAvailable.value;
    state(type).available.value = filterAvailableSources(
      raw,
      state(type).installed.value,
    );

    detectUpdates(raw, type);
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
      Extension.normalizeRepoUrl(
        urlWithoutScheme,
        allowCuttlyShortcode: true,
      ),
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
              ? Extension.normalizeRepoUrl(
                  subStr,
                  allowCuttlyShortcode: true,
                )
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

    final extensions = await compute(_parseExtensions, (
      res.body,
      indexUrl,
      type,
    ));
    await updateRepoExtensionCount(repo, type, extensions.length);
    return extensions;
  }

  @override
  void detectUpdates(List<Source> available, ItemType type) {
    final installed = state(type).installed.value.cast<CdSource>().toList();

    final repoMap = <String, CdSource>{};
    for (final s in available.cast<CdSource>()) {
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
      CdSource? repo;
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
      if ((inst.iconUrl == null || inst.iconUrl!.isEmpty) &&
          repo.iconUrl != null &&
          repo.iconUrl!.isNotEmpty) {
        installed[i] = inst..iconUrl = repo.iconUrl;
        changed = true;
      }
    }

    if (changed) {
      state(type).installed.value = List.unmodifiable(installed);
    }
  }

  static List<Source> _parseExtensions(
    (String body, String repoUrl, ItemType itemType) args,
  ) {
    final (body, repoUrl, itemType) = args;

    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];

    final results = <Source>[];
    for (final e in decoded) {
      if (e is! Map) continue;
      final json = Map<String, dynamic>.from(e);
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

      results.add(CdSource(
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
      ));
    }
    return List<Source>.unmodifiable(results);
  }

  @override
  List<ExtensionSetting> settings(context) => [];
}

class CloudStreamDesktopPlugin extends DownloadablePlugin {
  @override
  String get name => "cloudStreamDesktop";

  @override
  String get fileName => "cloudStreamDesktop-plugin.jar";
}
