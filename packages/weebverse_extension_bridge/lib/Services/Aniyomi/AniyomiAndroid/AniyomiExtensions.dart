import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:install_plugin/install_plugin.dart';
import 'package:installed_apps/installed_apps.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../Extensions/DownloadablePlugin.dart';
import '../../../Extensions/ExtensionBridge.dart';
import '../../../Extensions/ExtensionSettings.dart';
import '../../../Logger.dart';
import '../../../NetworkClient.dart';
import '../../../Settings/KvStore.dart';
import '../../../weebverse_extension_bridge.dart';
import '../../Network.dart';
import '../../Shared/TachiyomiRepo.dart';
import '../../Shared/ZipValidation.dart';
import '../AniyomiSourceMethods.dart';
import 'Models/Source.dart';

class AniyomiExtensions extends Extension with TachiyomiRepoBackend {
  final _client = MClient.init();

  @override
  http.Client get repoClient => _client;

  @override
  List<Source> Function((Uint8List body, String repoUrl, ItemType type))
  get parseIndexIsolate => _parseExtensions;

  @override
  String get id => 'aniyomi';

  @override
  String get name => 'Aniyomi';

  @override
  bool get supportsNovel => false;

  @override
  String get icon =>
      "packages/weebverse_extension_bridge/assets/images/aniyomi.png";

  @override
  (Type, SourceMethods Function(Source)) get sourceMethodFactories => (
    ASource,
    (source) =>
        AniyomiSourceMethods(source as ASource, MethodChannelBridge(platform)),
  );

  @override
  DownloadablePlugin plugin = AniyomiPlugin();
  final platform = const MethodChannel('aniyomiExtensionBridge');

  @override
  Future<bool> onInitialize() async {
    if (Platform.isAndroid) {
      plugin.installed.value = true; // Built-in on Android
    } else {
      plugin.installed.value = await plugin.isInstalled();
      if (!plugin.installed.value) return false;
    }

    try {
      final filePath = await plugin.getPath();
      await platform.invokeMethod('loadPlugin', {"path": filePath});
    } catch (_) {}

    try {
      await BridgeChannels.init();
    } catch (_) {}

    var context = WeebVerseExtensionBridge.context;
    if (context.network != null) {
      try {
        await platform.invokeMethod(
          'initClient',
          jsonEncode({
            'dns': context.network?.dns,
            'proxy': context.network?.proxy,
            'userAgent': context.network?.userAgent,
          }),
        );
      } catch (_) {
        // initClient may not be implemented on all native backends
      }
    }
    return true;
  }

  @override
  bool get refreshExtensionCountOnFetch => true;

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    await super.fetchInstalledAnimeExtensions();

    anime.installed.value = await _loadInstalled(
      'getInstalledAnimeExtensions',
      ItemType.anime,
    );
    reconcileInstalledWithAvailable(ItemType.anime);
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    await super.fetchInstalledMangaExtensions();

    manga.installed.value = await _loadInstalled(
      'getInstalledMangaExtensions',
      ItemType.manga,
    );
    reconcileInstalledWithAvailable(ItemType.manga);
  }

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

  final Map<String, Stream<double>> _installsInFlight = {};

  @override
  Stream<double> installSource(Source source) {
    final s = source as ASource;
    final inFlightKey = (s.pkgName != null && s.pkgName!.isNotEmpty)
        ? '${s.itemType?.name ?? ''}:${s.pkgName}'
        : (s.id ?? '');

    // Without this, a double-tap (or multi-source APK update) runs concurrent
    // downloads/writes against the same target APK file.
    if (inFlightKey.isNotEmpty) {
      final inFlight = _installsInFlight[inFlightKey];
      if (inFlight != null) return inFlight;
    }

    final stream = progressStream((report) async {
      try {
        await _installSourceImpl(source, report);
      } finally {
        if (inFlightKey.isNotEmpty) _installsInFlight.remove(inFlightKey);
      }
    });

    if (inFlightKey.isNotEmpty) {
      _installsInFlight[inFlightKey] = stream;
    }

    return stream;
  }

  Future<void> _installSourceImpl(
    Source source,
    void Function(double) report,
  ) async {
    final aSource = source as ASource;
    final bool isPrivate = getVal('aniyomiInstallPrivate') ?? false;
    final type = source.itemType!;
    if (aSource.apkUrl == null) {
      throw Exception('Source APK URL is required for installation.');
    }

    final progressId = aSource.id;
    if (progressId != null) {
      state(type).installProgress[progressId] = 0.0;
    }

    try {
      final packageName =
          aSource.pkgName ??
          aSource.apkUrl!.split('/').last.replaceAll('.apk', '');

      final apkFileName = '$packageName.apk';

      if (isPrivate) {
        final extDir = await WeebVerseExtensionBridge.context.getDirectory(
          subPath: 'bridge/aniyomi-extensions/${aSource.itemType?.name ?? 'anime'}',
          useSystemPath: false,
          useCustomPath: true,
        );

        if (extDir == null) {
          throw Exception('Failed to get extension directory');
        }

        // Native loaders expect anime APKs inside 'exts' and manga APKs inside 'exts_manga'
        final subFolder = type == ItemType.manga ? 'exts_manga' : 'exts';
        final extsDir = Directory(path.join(extDir.path, subFolder));
        await extsDir.create(recursive: true);

        final file = File(path.join(extsDir.path, apkFileName));

        await downloadPackageFile(
          _client,
          aSource.apkUrl!,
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

        if (!await hasZipSignature(file)) {
          try {
            await file.delete();
          } catch (_) {}
          throw Exception('Downloaded extension is not a valid APK archive');
        }

        try {
          await platform.invokeMethod<bool>('installSourceInternal', {
            'apkPath': file.path,
            'isAnime': type == ItemType.anime,
          });
        } catch (_) {}

        Logger.log('Installed PRIVATE extension: ${aSource.pkgName}');
      } else {
        final tempDir = await getTemporaryDirectory();

        final apkFile = File(path.join(tempDir.path, apkFileName));

        await downloadPackageFile(
          _client,
          aSource.apkUrl!,
          apkFile.path,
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

        if (!await hasZipSignature(apkFile)) {
          try {
            await apkFile.delete();
          } catch (_) {}
          throw Exception('Downloaded extension is not a valid APK archive');
        }

        bool installedInternal = false;
        try {
          final res = await platform.invokeMethod<bool>('installSourceInternal', {
            'apkPath': apkFile.path,
            'isAnime': type == ItemType.anime,
          });
          installedInternal = res == true;
        } catch (e) {
          Logger.log('Internal installation failed, falling back to system installer: $e');
        }

        if (!installedInternal) {
          final result = await InstallPlugin.installApk(
            apkFile.path,
            appId: '',
          );

          if (result['isSuccess'] != true) {
            throw Exception(
              'Installation failed: '
              '${result['errorMessage'] ?? 'Unknown error'}',
            );
          }
          Logger.log('Installed SHARED extension: $packageName');
        } else {
          Logger.log('Installed INTERNAL extension: $packageName');
        }

        if (await apkFile.exists()) {
          await apkFile.delete();
        }
      }

      switch (aSource.itemType) {
        case ItemType.anime:
          await fetchInstalledAnimeExtensions();
          break;

        case ItemType.manga:
          await fetchInstalledMangaExtensions();
          break;

        case ItemType.novel:
          break;

        default:
          throw Exception('Unsupported item type: ${source.itemType}');
      }
      final raw = state(type).rawAvailable.value;
      if (raw.isNotEmpty) {
        reconcileInstalledWithAvailable(type);
      } else {
        final avail = state(type).available;
        avail.value = avail.value.where((e) => e.id != aSource.id).toList();
      }
    } catch (e) {
      Logger.log('Error installing source: $e');
      rethrow;
    } finally {
      if (progressId != null) {
        state(type).installProgress.remove(progressId);
      }
    }
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as ASource;
    final type = source.itemType!;
    // Resolve a package name without dereferencing a possibly-null apkUrl: an
    // installed source loaded from the native side may not carry apkUrlOverride,
    // and the derived getter can be null.
    final fallbackPkg =
        s.pkgName ??
        s.apkName?.replaceAll('.apk', '') ??
        s.apkUrl?.split('/').last.replaceAll('.apk', '') ??
        s.id ??
        '';
    try {
      if (s.isShared == false) {
        try {
          await platform.invokeMethod<bool>('uninstallSourceInternal', {
            'packageName': fallbackPkg,
            'isAnime': type == ItemType.anime,
          });
        } catch (_) {}

        final baseDir = await WeebVerseExtensionBridge.context.getDirectory(
          subPath: 'bridge/aniyomi-extensions/${type.name}',
          useSystemPath: false,
          useCustomPath: true,
        );

        final primarySub = type == ItemType.manga ? 'exts_manga' : 'exts';
        final apkFileNames = <String>{
          if (s.apkName != null && s.apkName!.isNotEmpty) s.apkName!,
          '$fallbackPkg.apk',
        };
        final candidatePaths = <String>{
          if (baseDir != null)
            for (final name in apkFileNames) path.join(baseDir.path, primarySub, name),
          if (baseDir != null && type == ItemType.manga)
            for (final name in apkFileNames) path.join(baseDir.path, 'exts', name),
        };
        var deletedAny = false;
        for (final p in candidatePaths) {
          final file = File(p);
          if (await file.exists()) {
            await file.delete();
            deletedAny = true;
          }
        }
        if (deletedAny) {
          Logger.log('Deleted private extension: ${s.pkgName}');
        } else {
          Logger.log('Private extension file not found: ${s.pkgName}');
        }
        switch (type) {
          case ItemType.anime:
            await fetchInstalledAnimeExtensions();
            break;
          case ItemType.manga:
            await fetchInstalledMangaExtensions();
            break;
          case ItemType.novel:
          case ItemType.movie:
            break;
        }
        final raw = state(type).rawAvailable.value;
        final installed = state(type).installed.value;
        if (raw.isNotEmpty) {
          state(type).available.value =
              Extension.filterAvailableAgainstInstalled(raw, installed);
          detectUpdates(raw, type);
        }
        return;
      }

      final packageName = s.pkgName;
      if (packageName == null || packageName.isEmpty) {
        throw Exception('Package name is required for uninstall.');
      }

      final isInstalled =
          await InstalledApps.isAppInstalled(packageName) ?? false;

      if (!isInstalled) {
        // The APK isn't actually present (install failed partway, or it was
        // removed outside the app) - still restore `available`/detectUpdates
        // the same way the two paths below do, instead of leaving the
        // source missing from both lists until an unrelated full refresh.
        switch (type) {
          case ItemType.anime:
            await fetchInstalledAnimeExtensions();
            break;
          case ItemType.manga:
            await fetchInstalledMangaExtensions();
            break;
          case ItemType.novel:
          case ItemType.movie:
            break;
        }
        state(type).installed.value = state(
          type,
        ).installed.value.where((e) => e.id != s.id).toList();

        final raw = state(type).rawAvailable.value;
        final installed = state(type).installed.value;
        if (raw.isNotEmpty) {
          state(type).available.value =
              Extension.filterAvailableAgainstInstalled(raw, installed);
          detectUpdates(raw, type);
        }
        return;
      }

      final success = await InstalledApps.uninstallApp(packageName) ?? false;
      if (!success) {
        throw Exception('Failed to initiate uninstallation for: $packageName');
      }

      final timeout = const Duration(seconds: 10);
      final start = DateTime.now();

      while (DateTime.now().difference(start) < timeout) {
        final stillInstalled =
            await InstalledApps.isAppInstalled(packageName) ?? false;
        if (!stillInstalled) break;
        await Future.delayed(const Duration(milliseconds: 500));
      }

      final finalCheck =
          await InstalledApps.isAppInstalled(packageName) ?? false;
      if (finalCheck) {
        throw Exception('Uninstallation timed out or was cancelled by user.');
      }

      Logger.log('Uninstalled shared extension: $packageName');

      switch (type) {
        case ItemType.anime:
          await fetchInstalledAnimeExtensions();
          break;
        case ItemType.manga:
          await fetchInstalledMangaExtensions();
          break;
        case ItemType.novel:
        case ItemType.movie:
          break;
      }

      final raw = state(type).rawAvailable.value;
      final installed = state(type).installed.value;
      if (raw.isNotEmpty) {
        state(type).available.value =
            Extension.filterAvailableAgainstInstalled(raw, installed);
        detectUpdates(raw, type);
      }
    } catch (e) {
      Logger.log('Error uninstalling source: $e');
      rethrow;
    }
  }

  @override
  Stream<double> updateSource(Source source) => installSource(source);

  @override
  Set<String> get schemes => {"aniyomi", "tachiyomi"};

  @override
  void handleSchemes(Uri uri) {
    final url = uri.queryParameters["url"];
    if (url != null && url.isNotEmpty) {
      addRepo(url, uri.scheme == "aniyomi" ? ItemType.anime : ItemType.manga);
    }
  }

  @override
  List<ExtensionSetting> settings(BuildContext context) {
    return [
      ExtensionSetting(
        name: "Install Extensions Privately",
        description:
            "Install extensions in a private directory (extensions won't be visible to other apps)",
        type: ExtensionSettingType.switchType,
        isChecked: getVal('aniyomiInstallPrivate') ?? false,
        onSwitchChange: (value) => setVal('aniyomiInstallPrivate', value),
        icon: Icons.lock_outline,
      ),
    ];
  }

  Future<List<Source>> _loadInstalled(String method, ItemType type) async {
    try {
      String privatePath = "";
      try {
        final extDir = await WeebVerseExtensionBridge.context.getDirectory(
          subPath: 'bridge/aniyomi-extensions/${type.name}',
          useSystemPath: false,
          useCustomPath: true,
        );
        if (extDir != null && await extDir.exists()) {
          privatePath = extDir.path;
        }
      } catch (_) {}

      final result = await platform.invokeMethod(
        method,
        privatePath,
      );

      if (result == null) return [];

      List<dynamic> rawList;
      if (result is String) {
        if (result.isEmpty) return [];
        rawList = jsonDecode(result);
      } else if (result is List) {
        rawList = result;
      } else {
        return [];
      }

      final parsed = rawList
          .map((e) {
            final map = Map<String, dynamic>.from(e as Map);
            map['itemType'] = type.index;
            final src = ASource.fromJson(map)..managerId = 'aniyomi';
            src.itemType = type;
            return src;
          })
          .toList(growable: false);

      final Map<String, List<ASource>> grouped = {};
      for (final s in parsed) {
        final key = s.pkgName ?? s.name ?? "unknown";
        grouped.putIfAbsent(key, () => []).add(s);
      }

      final resultList = <ASource>[];
      for (final group in grouped.values) {
        final nameCounts = <String, int>{};
        for (final s in group) {
          final n = s.name ?? '';
          nameCounts[n] = (nameCounts[n] ?? 0) + 1;
        }
        for (final s in group) {
          final n = s.name ?? '';
          if ((nameCounts[n] ?? 0) > 1 && (s.lang?.isNotEmpty ?? false)) {
            s.name = '$n (${s.lang})';
          }
          resultList.add(s);
        }
      }

      return resultList;
    } catch (e, st) {
      Logger.log('Error in Aniyomi _loadInstalled($method, $type): $e\n$st');
      return [];
    }
  }

  static List<ASource> _parseExtensions(
    (Uint8List body, String repoUrl, ItemType itemType) args,
  ) => parseTachiyomiIndexBytes<ASource>(
    args.$1,
    args.$2,
    args.$3,
    prefixes: const {
      'Aniyomi: ': ItemType.anime,
      'AniZen: ': ItemType.anime,
      'Tachiyomi: ': ItemType.manga,
    },
    factory: _sourceFromEntry,
  );

  static ASource _sourceFromEntry(TachiyomiRepoEntry e) => ASource(
    id: e.id,
    name: e.name,
    pkgName: e.pkgName,
    apkName: e.apkName,
    lang: e.lang,
    version: e.version,
    isNsfw: e.isNsfw,
    itemType: e.itemType,
    repo: e.repo,
    iconUrl: e.iconUrl,
    apkUrlOverride: e.apkUrl,
    jarUrl: e.jarUrl,
    managerId: 'aniyomi',
    isShared: false,
  );
}

class AniyomiPlugin extends DownloadablePlugin {
  @override
  String get name => "aniyomiAndroid";

  @override
  String get fileName => "aniyomiAndroid-plugin.apk";
}
