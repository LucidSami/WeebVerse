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

    final rawPluginUrl = s.pluginUrl;
    if (rawPluginUrl == null || rawPluginUrl.isEmpty) {
      throw Exception("Plugin URL missing");
    }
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
    final file = File(
      path.join(
        dir!.path,
        "${_safeFileBaseName(s.internalName ?? s.name ?? s.id ?? 'extension')}$suffix",
      ),
    );

    final progressId = s.id;
    if (progressId != null) {
      state(type).installProgress[progressId] = 0.0;
    }

    try {
      await downloadPackageFile(
        _client,
        pluginUrl,
        file.path,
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
    } finally {
      if (progressId != null) {
        state(type).installProgress.remove(progressId);
      }
    }

    if (!await hasZipSignature(file)) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      throw Exception('Downloaded plugin is not a valid archive');
    }

    await _deleteCachedJar(file);

    final avail = state(type).available;

    avail.value = avail.value.where((e) => e.id != s.id).toList();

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

    final candidateBaseNames = <String>{
      if (s.internalName != null && s.internalName!.isNotEmpty)
        _safeFileBaseName(s.internalName!).toLowerCase(),
      if (s.name != null && s.name!.isNotEmpty)
        _safeFileBaseName(s.name!).toLowerCase(),
      if (s.id != null && s.id!.isNotEmpty)
        _safeFileBaseName(s.id!).toLowerCase(),
    };

    await for (final entity in dir!.list()) {
      if (entity is! File) continue;
      var baseName = path.basenameWithoutExtension(entity.path);
      if (candidateBaseNames.contains(baseName.toLowerCase())) {
        pluginFile = entity;
        break;
      }
    }

    if (pluginFile != null) {
      await _deleteCachedJar(pluginFile);
      await pluginFile.delete();
      Logger.log("Deleted private extension: ${s.name}");
    } else {
      Logger.log("Private extension file not found: ${s.name}");
    }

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
    final installedIds = state(type).installed.value.map((e) => e.id).toSet();

    state(type).available.value = List.unmodifiable(
      raw.where((e) => !installedIds.contains(e.id)),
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

    final repoMap = {
      for (var s in available.cast<CdSource>()) s.id?.toLowerCase(): s,
    };

    var changed = false;

    for (var i = 0; i < installed.length; i++) {
      final inst = installed[i];
      final repo = repoMap[inst.id?.toLowerCase()];

      if (repo == null) continue;

      if (compareVersions(repo.version ?? "0", inst.version ?? "0") > 0) {
        installed[i] = inst
          ..hasUpdate = true
          ..pluginUrl = repo.pluginUrl
          ..versionLast = repo.version;
        changed = true;
      } else if (inst.hasUpdate == true) {
        installed[i] = inst..hasUpdate = false;
        changed = true;
      }
      if (repo.iconUrl != inst.iconUrl) {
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
