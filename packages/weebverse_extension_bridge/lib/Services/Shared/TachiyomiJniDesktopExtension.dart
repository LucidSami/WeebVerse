import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../Logger.dart';
import '../../weebverse_extension_bridge.dart';
import 'PackagedSource.dart';
import 'TachiyomiRepo.dart';
import 'ZipValidation.dart';

/// `installSource` / `updateSource` / `uninstallSource` for the desktop
/// (JVM-sidecar) Tachiyomi backends — Aniyomi, IReader and Tsundoku.
///
/// All three were byte-identical bar the `bridge/<name>` data directory and the
/// concrete `Source` subtype; both are abstracted behind [jniDataDir] and
/// [PackagedSource]. The package file is downloaded into
/// `bridge/<jniDataDir>/extensions/<type>/` and the JVM side picks it up from
/// there on the next `getInstalled…` scan, so there's nothing else to call.
mixin TachiyomiJniDesktopExtension on Extension {
  /// HTTP client for the package download. Aniyomi/Tsundoku desktop already
  /// expose this for [TachiyomiRepoBackend]; IReader desktop supplies its own.
  http.Client get repoClient;

  /// Directory segment under `bridge/` that this backend keeps its extensions
  /// in — `'aniyomi'`, `'ireader'`, `'tsundoku'`.
  String get jniDataDir;

  Future<Directory?> _extensionsDir(ItemType type) =>
      WeebVerseExtensionBridge.context.getDirectory(
        subPath: 'bridge/$jniDataDir/extensions/${type.toString()}',
        useSystemPath: false,
        useCustomPath: true,
      );

  final Map<String, Stream<double>> _installsInFlight = {};
  final Set<String> _inFlightPackageFiles = {};

  bool isPackageFileInFlight(String fileName) =>
      _inFlightPackageFiles.contains(fileName);

  @override
  Stream<double> installSource(Source source) {
    final s = source as PackagedSource;
    final inFlightKey = s.pkgName?.isNotEmpty == true
        ? '${s.itemType?.name ?? ''}:${s.pkgName}'
        : (s.id ?? s.apkName ?? s.name ?? '');

    if (inFlightKey.isNotEmpty) {
      final existing = _installsInFlight[inFlightKey];
      if (existing != null) return existing;
    }

    final stream = progressStream((report) async {
      try {
        await _installSourceImpl(s, report);
      } finally {
        if (inFlightKey.isNotEmpty) {
          _installsInFlight.remove(inFlightKey);
        }
      }
    });

    if (inFlightKey.isNotEmpty) {
      _installsInFlight[inFlightKey] = stream;
    }
    return stream;
  }

  Future<void> _installSourceImpl(
    PackagedSource s,
    void Function(double) report,
  ) async {
    final type = s.itemType!;

    final downloadUrl = s.apkUrl;
    if (downloadUrl == null || downloadUrl.isEmpty) {
      throw Exception("APK URL missing");
    }

    final urlBaseName = p.basename(Uri.parse(downloadUrl).path);
    var fileName = s.apkName ??
        (s.pkgName != null && s.pkgName!.isNotEmpty
            ? '${s.pkgName}.apk'
            : urlBaseName);
    fileName = p.basename(fileName.split('?').first);
    if (fileName.isEmpty) {
      throw Exception("Can't determine a file name for ${s.name}");
    }
    if (!fileName.toLowerCase().endsWith('.apk')) {
      fileName = '$fileName.apk';
    }

    final dir = await _extensionsDir(type);
    if (dir == null) {
      throw Exception("Failed to resolve extension directory");
    }
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, fileName));

    final oldApkPath = s.apkPath;
    final progressId = s.id;
    if (progressId != null) {
      state(type).installProgress[progressId] = 0.0;
    }

    _inFlightPackageFiles.add(fileName);
    try {
      try {
        await downloadPackageFile(
          repoClient,
          downloadUrl,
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
        throw Exception('Downloaded extension is not a valid APK archive');
      }

      // Delete stale converted jar for this package so dex2jar rebuilds cleanly
      if (s.pkgName != null && s.pkgName!.isNotEmpty) {
        final staleJar = File(p.join(dir.path, 'jar', '${s.pkgName}.jar'));
        if (await staleJar.exists()) {
          try {
            await staleJar.delete();
          } catch (_) {}
        }
      }

      s.apkPath = file.path;

      if (oldApkPath != null && oldApkPath != file.path) {
        final oldFile = File(oldApkPath);
        if (await oldFile.exists()) {
          await oldFile.delete();
          Logger.log('Deleted old extension: ${oldFile.path}');
        }
      }

      await fetchInstalledExtensions(type);
      final installed = state(type).installed.value;
      final didLoad = installed.any((inst) {
        if (inst is PackagedSource) {
          if (inst.apkPath == file.path) return true;
          if (s.pkgName != null &&
              s.pkgName!.isNotEmpty &&
              inst.pkgName == s.pkgName) {
            return true;
          }
        }
        return s.id != null && inst.id == s.id;
      });

      if (!didLoad) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
        throw Exception(
          'Failed to load ${s.name ?? fileName} in desktop runtime',
        );
      }

      final raw = state(type).rawAvailable.value;
      if (raw.isNotEmpty) {
        state(type).available.value = Extension.filterAvailableAgainstInstalled(
          raw,
          installed,
        );
        detectUpdates(raw, type);
      } else {
        final avail = state(type).available;
        avail.value = avail.value.where((e) => e.id != s.id).toList();
      }
    } finally {
      _inFlightPackageFiles.remove(fileName);
    }
  }

  @override
  Stream<double> updateSource(Source source) => installSource(source);

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as PackagedSource;
    final type = source.itemType!;

    final baseDir = await _extensionsDir(type);
    if (baseDir == null) return;

    final candidateNames = <String>{
      if (s.apkPath != null) p.basename(s.apkPath!),
      if (s.apkName != null) s.apkName!,
      if (s.pkgName != null && s.pkgName!.isNotEmpty) '${s.pkgName}.apk',
      if (s.id != null && s.id!.isNotEmpty) '${s.id}.apk',
    };

    var deleted = false;
    for (final name in candidateNames) {
      final file = File(p.join(baseDir.path, name));
      if (await file.exists()) {
        await file.delete();
        deleted = true;
        Logger.log('Deleted extension APK: ${file.path}');
      }
    }

    if (s.pkgName != null && s.pkgName!.isNotEmpty) {
      final jarFile = File(p.join(baseDir.path, 'jar', '${s.pkgName}.jar'));
      if (await jarFile.exists()) {
        await jarFile.delete();
      }
      final iconFile = File(p.join(baseDir.path, 'icons', '${s.pkgName}.png'));
      if (await iconFile.exists()) {
        await iconFile.delete();
      }
    }

    if (!deleted) {
      Logger.log('Extension APK file not found for uninstall: ${s.name}');
    }

    await fetchInstalledExtensions(type);
    final raw = state(type).rawAvailable.value;
    state(type).available.value = Extension.filterAvailableAgainstInstalled(
      raw,
      state(type).installed.value,
    );
    detectUpdates(raw, type);
  }
}
