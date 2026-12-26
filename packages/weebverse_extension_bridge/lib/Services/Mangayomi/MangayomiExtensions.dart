import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/Source.dart';
import '../../NetworkClient.dart';
import '../../Settings/KvStore.dart';
import 'MangayomiSourceMethods.dart';
import 'Models/Source.dart';
import 'Util/lib.dart';

class MangayomiExtensions extends Extension {
  static final _client = MClient.init();

  @override
  String get id => 'mangayomi';

  @override
  String get name => 'Mangayomi';

  @override
  String get icon =>
      "packages/weebverse_extension_bridge/assets/images/mangayomi.png";
  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories =>
      (MSource, (source) => MangayomiSourceMethods(source as MSource));

  @override
  Future<void> fetchAnimeExtensions() async {
    await super.fetchAnimeExtensions();
    anime.available.value = await fetchExtensions(ItemType.anime);
  }

  @override
  Future<void> fetchMangaExtensions() async {
    await super.fetchMangaExtensions();
    manga.available.value = await fetchExtensions(ItemType.manga);
  }

  @override
  Future<void> fetchNovelExtensions() async {
    await super.fetchNovelExtensions();
    novel.available.value = await fetchExtensions(ItemType.novel);
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    await super.fetchInstalledAnimeExtensions();
    anime.installed.value = _loadInstalled(ItemType.anime);
    reconcileInstalledWithAvailable(ItemType.anime);
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    await super.fetchInstalledMangaExtensions();
    manga.installed.value = _loadInstalled(ItemType.manga);
    reconcileInstalledWithAvailable(ItemType.manga);
  }

  @override
  Future<void> fetchInstalledNovelExtensions() async {
    await super.fetchInstalledNovelExtensions();
    novel.installed.value = _loadInstalled(ItemType.novel);
    reconcileInstalledWithAvailable(ItemType.novel);
  }

  Future<(String body, String url)> _fetchSourceCodeWithCandidates(
    MSource m,
    ItemType type,
  ) async {
    String? targetUrl = m.sourceCodeUrl;
    final raw = state(type).rawAvailable.value;
    final matching = raw
        .whereType<MSource>()
        .where(
          (s) =>
              s.id == m.id ||
              (s.name != null &&
                  m.name != null &&
                  s.name!.toLowerCase() == m.name!.toLowerCase()),
        )
        .toList();
    MSource? repoEntry;
    if (matching.isNotEmpty) {
      repoEntry = matching.first;
      targetUrl = repoEntry.sourceCodeUrl ?? targetUrl;
    }

    final ext = (repoEntry?.sourceCodeLanguage ?? m.sourceCodeLanguage) ==
            SourceCodeLanguage.dart
        ? 'dart'
        : 'js';

    final candidates = <String>[];
    if (targetUrl != null && targetUrl.isNotEmpty) {
      if (!targetUrl.endsWith('/')) {
        candidates.add(targetUrl);
      } else {
        final name = m.name ?? '';
        final lang = m.lang ?? 'en';
        final typeStr = type.name;
        candidates.add('${targetUrl}${typeStr}/src/$lang/$name.$ext');
        candidates.add('${targetUrl}${typeStr}/src/$lang/${name.toLowerCase()}.$ext');
        candidates.add('${targetUrl}${typeStr}/src/all/$name.$ext');
        candidates.add('${targetUrl}${typeStr}/src/all/${name.toLowerCase()}.$ext');
        candidates.add('${targetUrl}src/$lang/$name.$ext');
        candidates.add('${targetUrl}src/$lang/${name.toLowerCase()}.$ext');
        candidates.add('${targetUrl}$lang/$name.$ext');
        candidates.add('${targetUrl}$name.$ext');
        candidates.add('${targetUrl}${name.toLowerCase()}.$ext');
        if (ext == 'js') {
          candidates.add('${targetUrl}${typeStr}/src/$lang/$name.dart');
          candidates.add('${targetUrl}$name.dart');
        }
      }
    }

    if (m.repo != null && m.repo!.isNotEmpty) {
      final lastSlash = m.repo!.lastIndexOf('/');
      final repoBase = lastSlash != -1 ? m.repo!.substring(0, lastSlash + 1) : m.repo!;
      final name = m.name ?? '';
      final lang = m.lang ?? 'en';
      final typeStr = type.name;
      final langFolder = ext == 'dart' ? 'dart' : 'javascript';
      candidates.add('${repoBase}$langFolder/${typeStr}/src/$lang/$name.$ext');
      candidates.add('${repoBase}$langFolder/${typeStr}/src/$lang/${name.toLowerCase()}.$ext');
      candidates.add('${repoBase}$langFolder/${typeStr}/src/all/$name.$ext');
      candidates.add('${repoBase}$langFolder/${typeStr}/src/all/${name.toLowerCase()}.$ext');
    }

    for (final candidate in candidates) {
      try {
        final res = await _client.get(Uri.parse(candidate)).timeout(const Duration(seconds: 10));
        if (res.statusCode == 200 && res.body.trim().isNotEmpty) {
          return (res.body, candidate);
        }
      } catch (_) {}
    }

    throw Exception("Extension download failed for all candidate URLs");
  }

  final Map<String, Stream<double>> _installsInFlight = {};
  final Map<String, Stream<double>> _updatesInFlight = {};

  @override
  Stream<double> installSource(Source source) {
    final id = source.id;
    if (id != null && _installsInFlight.containsKey(id)) {
      return _installsInFlight[id]!;
    }
    // No streamed download here - Mangayomi sources are small JS/Dart
    // scripts, not a binary worth byte-progress.
    late final Stream<double> stream;
    stream = progressStream((_) async {
      final m = source as MSource;
      final type = m.itemType!;
      try {
        final (sourceCode, workingUrl) = await _fetchSourceCodeWithCandidates(m, type);

        invalidateExtensionService(m.id);

        final installed = MSource.fromJson(m.toJson())
          ..sourceCode = sourceCode
          ..sourceCodeUrl = workingUrl
          ..hasUpdate = false
          ..versionLast = null;

        String headers = '{}';
        try {
          final service = getExtensionService(installed);
          try {
            headers = jsonEncode(service.getHeaders());
          } catch (e) {
            Logger.log("Failed to get headers for ${installed.name}: $e");
          } finally {
            releaseExtensionService(installed, service);
          }
        } catch (e) {
          Logger.log("Failed to initialize service for ${installed.name}: $e");
        }

        installed.headers = headers;

        final list = _loadInstalled(type);

        list.removeWhere((e) => e.id == m.id);
        list.add(installed);

        _saveInstalled(list, type);

        state(type).installed.value = List.unmodifiable(list);

        final avail = state(type).available;
        avail.value = avail.value.where((e) => e.id != m.id).toList();
        final updatedRaw = state(type).rawAvailable.value;
        detectUpdates(updatedRaw, type);
      } catch (e) {
        Logger.log("Install failed ${m.id}: $e");
        rethrow;
      } finally {
        if (id != null && _installsInFlight[id] == stream) {
          _installsInFlight.remove(id);
        }
      }
    });
    if (id != null) {
      _installsInFlight[id] = stream;
    }
    return stream;
  }

  @override
  void dispose() {
    super.dispose();
    disposeAllExtensionServices();
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as MSource;

    try {
      final type = s.itemType!;
      final installed = _loadInstalled(type);

      installed.removeWhere((e) => e.id == s.id);
      invalidateExtensionService(s.id);

      _saveInstalled(installed, type);
      state(type).installed.value = List.unmodifiable(installed);

      final raw = state(type).rawAvailable.value;
      final installedIds = installed.map((e) => e.id).toSet();

      state(type).available.value = List.unmodifiable(
        raw.where((e) => !installedIds.contains(e.id)),
      );
      detectUpdates(raw, type);
    } catch (e) {
      Logger.log("Uninstall failed ${s.id}: $e");
    }
  }

  @override
  Stream<double> updateSource(Source source) {
    final id = source.id;
    if (id != null && _updatesInFlight.containsKey(id)) {
      return _updatesInFlight[id]!;
    }
    late final Stream<double> stream;
    stream = progressStream((_) async {
      try {
        final s = source as MSource;
        final type = s.itemType!;
        final (sourceCode, workingUrl) = await _fetchSourceCodeWithCandidates(s, type);

        invalidateExtensionService(s.id);

        final installed = _loadInstalled(type);

        final index = installed.indexWhere((e) => e.id == s.id);
        if (index == -1) return;

        final raw = state(type).rawAvailable.value;
        final repoMatch = raw
            .whereType<MSource>()
            .where(
              (e) =>
                  e.id == s.id ||
                  (e.name != null &&
                      s.name != null &&
                      e.name!.toLowerCase() == s.name!.toLowerCase()),
            )
            .firstOrNull;

        installed[index] = installed[index]
          ..sourceCode = sourceCode
          ..sourceCodeUrl = workingUrl
          ..sourceCodeLanguage =
              repoMatch?.sourceCodeLanguage ?? installed[index].sourceCodeLanguage
          ..version = repoMatch?.version ?? s.versionLast ?? s.version
          ..versionLast = null
          ..iconUrl = repoMatch?.iconUrl ?? installed[index].iconUrl
          ..baseUrl = repoMatch?.baseUrl ?? installed[index].baseUrl
          ..isNsfw = repoMatch?.isNsfw ?? installed[index].isNsfw
          ..hasUpdate = false;

        String headers = installed[index].headers ?? '{}';
        try {
          final service = getExtensionService(installed[index]);
          try {
            headers = jsonEncode(service.getHeaders());
          } catch (_) {} finally {
            releaseExtensionService(installed[index], service);
          }
        } catch (_) {}
        installed[index].headers = headers;

        _saveInstalled(installed, type);

        state(type).installed.value = List.unmodifiable(installed);
        detectUpdates(raw, type);
      } finally {
        if (id != null && _updatesInFlight[id] == stream) {
          _updatesInFlight.remove(id);
        }
      }
    });
    if (id != null) {
      _updatesInFlight[id] = stream;
    }
    return stream;
  }

  @override
  void detectUpdates(List<Source> available, ItemType type) {
    final installed = _loadInstalled(type);

    final repoMap = <String?, Source>{};
    final repoByName = <String, Source>{};
    for (final s in available) {
      final existingId = repoMap[s.id];
      if (existingId == null ||
          compareVersions(s.version ?? "0", existingId.version ?? "0") > 0) {
        repoMap[s.id] = s;
      }
      if (s.name != null && s.name!.isNotEmpty) {
        final key = s.name!.toLowerCase();
        final existingName = repoByName[key];
        if (existingName == null ||
            compareVersions(s.version ?? "0", existingName.version ?? "0") > 0) {
          repoByName[key] = s;
        }
      }
    }

    bool changed = false;

    for (var i = 0; i < installed.length; i++) {
      final inst = installed[i];
      final repo = repoMap[inst.id] ?? (inst.name != null ? repoByName[inst.name!.toLowerCase()] : null);

      if (repo == null) continue;

      final hasUpdate =
          compareVersions(repo.version ?? "0", inst.version ?? "0") > 0;

      if (hasUpdate) {
        installed[i] = inst
          ..hasUpdate = true
          ..sourceCodeUrl =
              (repo is MSource ? repo.sourceCodeUrl : null) ?? inst.sourceCodeUrl
          ..versionLast = repo.version;
        changed = true;
      } else if (inst.hasUpdate == true || inst.versionLast != null) {
        // Repo caught up (e.g. the extension was updated) — drop the flag so
        // the UI stops offering an update that would be a no-op.
        installed[i] = inst
          ..hasUpdate = false
          ..versionLast = null;
        changed = true;
      }
    }

    if (changed) {
      _saveInstalled(installed, type);
      state(type).installed.value = List.unmodifiable(installed);
    }
  }

  @override
  Stream<double> addRepo(String repoUrl, ItemType type) {
    return progressStream((_) async {
      try {
        final inputUrl = Extension.normalizeRepoUrl(repoUrl);
        if (inputUrl.isEmpty) {
          throw Exception("Invalid URL");
        }

        final uri = Uri.tryParse(inputUrl);
        if (uri == null || !uri.hasScheme) {
          throw Exception("Invalid URL");
        }

        final repos = loadRepos(type);

        if (repos.any((r) => r.url == inputUrl)) {
          return;
        }

        final res = await _client.get(uri).timeout(const Duration(seconds: 15));
        if (res.statusCode != 200) {
          throw Exception("Failed to fetch repo (${res.statusCode})");
        }
        final bytes = res.bodyBytes;
        final isGzipped = bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;
        final bodyStr = isGzipped
            ? utf8.decode(gzip.decode(bytes), allowMalformed: true)
            : utf8.decode(bytes, allowMalformed: true);
        final decoded = jsonDecode(bodyStr);
        if (decoded is! List) {
          throw Exception("Invalid repository index format");
        }

        final repo = Repo(name: repoNameFromUrl(inputUrl), url: inputUrl);
        final updatedRepos = List<Repo>.from(repos)..add(repo);

        saveRepos(updatedRepos, type);
        state(type).repos.value = updatedRepos;
        await selectRepo(repo, type);
      } catch (e) {
        Logger.log("Failed to add repo $repoUrl: $e");
        rethrow;
      }
    });
  }

  @override
  Future<List<Source>> fetchRepo(Repo repo, ItemType type) async {
    final indexUrl = repo.url;
    final res = await _client
        .get(Uri.parse(indexUrl))
        .timeout(const Duration(seconds: 10));

    if (res.statusCode == 200) {
      final bytes = res.bodyBytes;
      final isGzipped = bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;
      final bodyStr = isGzipped
          ? utf8.decode(gzip.decode(bytes), allowMalformed: true)
          : res.body;
      var extensions = await compute(_parseExtensions, (
        bodyStr,
        indexUrl,
        type,
      ));
      await updateRepoExtensionCount(repo, type, extensions.length);

      return extensions;
    }
    return [];
  }

  static List<Source> _parseExtensions(
    (String body, String repoUrl, ItemType itemType) args,
  ) {
    final (body, repoUrl, itemType) = args;

    final decoded = jsonDecode(body);

    if (decoded is! List) return const [];

    final sources = <Source>[];

    for (final e in decoded) {
      final ext = Map<String, dynamic>.from(e);
      sources.add(MSource.fromJson(ext)
        ..repo = repoUrl
        ..managerId = 'mangayomi');
    }

    return sources.where((s) => s.itemType == itemType).toList(growable: false);
  }

  List<MSource> _loadInstalled(ItemType type) {
    final encoded = getVal<List<String>>('$id-Installed-${type.name}');
    if (encoded == null) return [];

    return encoded
        .map((e) => MSource.fromJson(jsonDecode(e))..managerId = 'mangayomi')
        .toList();
  }

  void _saveInstalled(List<MSource> list, ItemType type) {
    setVal(
      '$id-Installed-${type.name}',
      list.map((e) => jsonEncode(e.toJson())).toList(),
    );
  }

  @override
  Set<String> get schemes => {"weebverse", "mangayomi"};

  @override
  void handleSchemes(Uri uri) {
    final qp = uri.queryParameters;

    if (uri.host == "add-repo") {
      final repoUrl = qp["repo_url"] ?? qp['url'] ?? qp['anime_url'];
      final mangaUrl = qp["manga_url"];
      final novelUrl = qp["novel_url"];

      if (mangaUrl != null && mangaUrl.isNotEmpty) {
        addRepo(mangaUrl, ItemType.manga);
      }

      if (novelUrl != null && novelUrl.isNotEmpty) {
        addRepo(novelUrl, ItemType.novel);
      }

      if (repoUrl != null && repoUrl.isNotEmpty) {
        addRepo(repoUrl, ItemType.anime);
      }
    }
  }
}
