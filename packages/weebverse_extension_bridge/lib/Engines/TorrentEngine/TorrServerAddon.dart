import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle, MethodChannel;
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../ExtensionBridge.dart';
import '../../Extensions/Addon.dart';
import '../../Logger.dart';
import '../../NetworkClient.dart';
import '../../Settings/KvStore.dart';
import 'Models/TorrentInfo.dart';
import 'Models/TorrServerSettings.dart';
import 'TorrServerController.dart';
import 'TorrServerControllerIos.dart';
import 'TorrServerControllerRust.dart';
import 'TorrServerControllerSubprocess.dart';

/// Downloads and installs the TorrServer binary for Windows, Linux, macOS,
/// and Android at app runtime.
///
/// iOS embeds `TorrServerKit.xcframework` at build time instead, so it's not
/// installable through this addon; use [TorrServerControllerIos] directly
/// there. Everywhere else, [binaryPath] hands back a plain downloaded file —
/// how it actually gets invoked (subprocess exec, dlopen/FFI, ...) is up to
/// the caller.
class TorrServerAddon extends Addon {
  late final _client = MClient.init();
  static const _foregroundChannel = MethodChannel('weebverse/torrent_service');

  TorrServerController? _controller;
  String? _activeHash;
  Timer? _autoStopTimer;

  /// Exposed files of the currently active torrent for multi-file switching.
  final RxList<TorrentFileStat> activeTorrentFiles = <TorrentFileStat>[].obs;
  final Rxn<int> activeFileId = Rxn<int>();

  String? get activeHash => _activeHash;
  bool get isRunning => _controller?.isRunning == true;

  TorrServerAddon();

  /// ExoPlayer-tuned TorrServer configuration:
  /// - 128 MB RAM cache prevents eviction across concurrent Range probes (header + EOF Cues + seek)
  /// - 300s disconnect timeout keeps swarm alive when ExoPlayer is paused
  /// - 50 connections + responsive reader mode for rapid seeking
  static const TorrServerSettings exoPlayerSettings = TorrServerSettings(
    cacheSize: 128 * 1024 * 1024,
    readerReadAHead: 95,
    preloadCache: 50,
    responsiveMode: true,
    retrackersMode: 1,
    torrentDisconnectTimeout: 300,
    connectionsLimit: 50,
  );

  static const List<String> _publicTrackers = [
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://exodus.desync.com:6969/announce',
    'udp://tracker.moeking.me:6969/announce',
    'http://nyaa.tracker.wf:7777/announce',
    'udp://open.demonii.com:1337/announce',
    'udp://tracker.openbittorrent.com:6969/announce',
  ];

  static const _streamableExtensions = {
    '.mp4',
    '.mkv',
    '.avi',
    '.mov',
    '.webm',
    '.m4v',
    '.flv',
    '.wmv',
    '.ts',
    '.mp3',
    '.flac',
    '.m4a',
    '.aac',
    '.ogg',
    '.wav',
  };

  /// Appends reliable public trackers to a `magnet:` URI when not already
  /// present, speeding up initial peer discovery for cold anime swarms.
  static String enhanceMagnetUrl(String url) {
    if (!url.toLowerCase().startsWith('magnet:')) return url;
    final buffer = StringBuffer(url);
    final lower = url.toLowerCase();
    for (final tracker in _publicTrackers) {
      final encoded = Uri.encodeComponent(tracker);
      if (!lower.contains(encoded.toLowerCase()) &&
          !lower.contains(tracker.toLowerCase())) {
        buffer.write('&tr=$encoded');
      }
    }
    return buffer.toString();
  }

  /// Extracts a plausible episode number from a torrent filename while filtering
  /// out resolution tokens (480/720/1080/2160) and release years (1990-2030).
  static double? parseEpisodeNumberFromFilename(String path) {
    final name = p.basenameWithoutExtension(path);
    final cleaned = name
        .replaceAll(RegExp(r'\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'\([^\)]*\)'), ' ')
        .replaceAll(
          RegExp(r'\b(?:480p?|720p?|1080p?|2160p?|x264|x265|h264|h265|10bit|aac|flac)\b',
              caseSensitive: false),
          ' ',
        );

    final explicit = RegExp(
      r'(?:ep(?:isode)?|e)[\s:.\-_]*(\d+(?:\.\d+)?)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (explicit != null) {
      return double.tryParse(explicit.group(1) ?? '');
    }

    final dashed = RegExp(r'(?:^|\s)[-–]\s*(\d+(?:\.\d+)?)(?:\s|$|\.)')
        .firstMatch(cleaned);
    if (dashed != null) {
      final val = double.tryParse(dashed.group(1) ?? '');
      if (val != null && (val < 1990 || val > 2030)) {
        return val;
      }
    }

    final nums = RegExp(r'\b(\d+(?:\.\d+)?)\b')
        .allMatches(cleaned)
        .map((m) => double.tryParse(m.group(1) ?? ''))
        .whereType<double>()
        .where((n) => n != 480 && n != 720 && n != 1080 && n != 2160)
        .where((n) => n < 1990 || n > 2030)
        .toList();

    return nums.isNotEmpty ? nums.last : null;
  }

  /// Selects a streamable file from [info], matching [episodeNumber] when
  /// provided before falling back to the largest streamable file.
  static TorrentFileStat? selectStreamableFile(
    TorrentInfo info, {
    String? episodeNumber,
  }) {
    final streamables = info.fileStats
        .where((f) => _streamableExtensions.contains(p.extension(f.path).toLowerCase()))
        .toList();
    if (streamables.isEmpty) return null;

    if (episodeNumber != null && episodeNumber.trim().isNotEmpty) {
      final targetEp = double.tryParse(episodeNumber.trim());
      if (targetEp != null) {
        final matched = <TorrentFileStat>[];
        for (final file in streamables) {
          final parsed = parseEpisodeNumberFromFilename(file.path);
          if (parsed != null && (parsed - targetEp).abs() < 0.01) {
            matched.add(file);
          }
        }
        if (matched.isNotEmpty) {
          matched.sort((a, b) => b.length.compareTo(a.length));
          return matched.first;
        }
      }
    }

    streamables.sort((a, b) => b.length.compareTo(a.length));
    return streamables.first;
  }

  Future<void> _setForegroundService(bool active) async {
    if (!Platform.isAndroid) return;
    try {
      await _foregroundChannel.invokeMethod(
        active ? 'startService' : 'stopService',
      );
    } catch (_) {}
  }

  /// Cancels any pending debounced server shutdown.
  void cancelScheduledStop() {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
  }

  /// Schedules server shutdown after [delay] unless cancelled by another stream.
  void scheduleStop({Duration delay = const Duration(seconds: 20)}) {
    cancelScheduledStop();
    _autoStopTimer = Timer(delay, () {
      _autoStopTimer = null;
      stop();
    });
  }

  /// Starts (if not already running) and returns the shared [TorrServerController].
  Future<TorrServerController> ensureStarted() async {
    cancelScheduledStop();
    final controller = _controller ??= Platform.isIOS
        ? TorrServerControllerIos()
        : TorrServerControllerRust.isAvailable
            ? TorrServerControllerRust()
            : TorrServerControllerSubprocess();

    if (!controller.isRunning) {
      await controller.start(
        customBinaryPath: controller is TorrServerControllerSubprocess
            ? await binaryPath
            : null,
        settings: exoPlayerSettings,
      );
    }

    return controller;
  }

  Future<String>? _startStreamFuture;

  /// Convenience wrapper mirroring the old libtorrent addon's `startStream`:
  /// adds [url] (a magnet URI, an `http(s)://` link to a `.torrent` file, or a
  /// local `.torrent` file path), waits for its metadata, picks the matching
  /// [episodeNumber] (or largest streamable file), triggers a lightweight head/tail
  /// preload, and returns the playable HTTP stream URL with filename.
  Future<String> startStream({
    required String url,
    String? title,
    String? category,
    String? poster,
    int? fileIndex,
    String? episodeNumber,
  }) {
    cancelScheduledStop();
    // Without this, two concurrent startStream() calls both pass
    // stopStream() and both add a torrent; whichever finishes last
    // overwrites _activeHash, silently orphaning the loser's torrent (and
    // its downloaded cache) on the server until the whole controller stops.
    final inFlight = _startStreamFuture;
    if (inFlight != null) return inFlight;

    final future = _startStreamImpl(
      url: url,
      title: title,
      category: category,
      poster: poster,
      fileIndex: fileIndex,
      episodeNumber: episodeNumber,
    );
    return _startStreamFuture = future.whenComplete(
      () => _startStreamFuture = null,
    );
  }

  Future<String> _startStreamImpl({
    required String url,
    String? title,
    String? category,
    String? poster,
    int? fileIndex,
    String? episodeNumber,
  }) async {
    final controller = await ensureStarted();
    await _setForegroundService(true);

    final enhancedUrl = enhanceMagnetUrl(url);
    await stopStream(keepService: true);

    late final TorrentInfo added;
    if (enhancedUrl.toLowerCase().startsWith("magnet:")) {
      added = await controller.addTorrent(
        magnet: enhancedUrl,
        title: title,
        category: category,
        poster: poster,
      );
    } else if (enhancedUrl.startsWith("http://") ||
        enhancedUrl.startsWith("https://")) {
      final torrentFile = await _downloadTorrentFile(enhancedUrl);
      try {
        added = await controller.addTorrent(
          torrentFile: await torrentFile.readAsBytes(),
          title: title,
          category: category,
          poster: poster,
        );
      } finally {
        if (await torrentFile.exists()) {
          await torrentFile.delete();
        }
      }
    } else {
      added = await controller.addTorrent(
        torrentFile: await File(enhancedUrl).readAsBytes(),
        title: title,
        category: category,
        poster: poster,
      );
    }

    _activeHash = added.hash;

    final info = await _waitForMetadata(controller, added.hash);
    activeTorrentFiles.assignAll(
      info.fileStats
          .where((f) => _streamableExtensions.contains(p.extension(f.path).toLowerCase()))
          .toList(),
    );

    TorrentFileStat? selected;
    if (fileIndex != null) {
      for (final f in info.fileStats) {
        if (f.id == fileIndex) {
          selected = f;
          break;
        }
      }
    }
    selected ??= selectStreamableFile(info, episodeNumber: episodeNumber);

    if (selected == null) {
      throw Exception("No streamable file found in torrent.");
    }

    activeFileId.value = selected.id;
    _triggerPreload(controller, info.hash, selected);

    return controller
        .streamUrl(
          info.hash,
          fileIndex: selected.id,
          fileName: selected.path,
        )
        .toString();
  }

  /// Switches to another file inside the currently active torrent without
  /// removing or re-adding the torrent.
  Future<String> switchFile(int fileId) async {
    final hash = _activeHash;
    final controller = _controller;
    if (hash == null || controller == null || !controller.isRunning) {
      throw Exception("No active torrent stream to switch file on.");
    }

    final file = activeTorrentFiles.where((f) => f.id == fileId).firstOrNull;
    activeFileId.value = fileId;
    if (file != null) {
      _triggerPreload(controller, hash, file);
    }
    return controller
        .streamUrl(
          hash,
          fileIndex: fileId,
          fileName: file?.path,
        )
        .toString();
  }

  void _triggerPreload(
    TorrServerController controller,
    String hash,
    TorrentFileStat file,
  ) {
    final preloadUri = controller.streamUrl(
      hash,
      fileIndex: file.id,
      fileName: file.path,
      preload: true,
    );
    unawaited(
      _client.get(preloadUri).timeout(const Duration(seconds: 2)).catchError(
            (_) => http.Response('', 200),
          ),
    );
  }

  Future<TorrentInfo> addTorrentAndGetInfo(String url, {String? title}) async {
    final controller = await ensureStarted();
    final enhancedUrl = enhanceMagnetUrl(url);
    late final TorrentInfo added;
    if (enhancedUrl.toLowerCase().startsWith("magnet:")) {
      added = await controller.addTorrent(
        magnet: enhancedUrl,
        title: title,
      );
    } else if (enhancedUrl.startsWith("http://") ||
        enhancedUrl.startsWith("https://")) {
      final torrentFile = await _downloadTorrentFile(enhancedUrl);
      try {
        added = await controller.addTorrent(
          torrentFile: await torrentFile.readAsBytes(),
          title: title,
        );
      } finally {
        if (await torrentFile.exists()) {
          await torrentFile.delete();
        }
      }
    } else {
      added = await controller.addTorrent(
        torrentFile: await File(enhancedUrl).readAsBytes(),
        title: title,
      );
    }
    _activeHash = added.hash;
    try {
      return await _waitForMetadata(controller, added.hash);
    } finally {
      if (_startStreamFuture == null) {
        scheduleStop(delay: const Duration(minutes: 2));
      }
    }
  }

  /// Removes the currently active torrent (added by [startStream]) and its
  /// cached data, if any.
  Future<void> stopStream({bool keepService = false}) async {
    final hash = _activeHash;
    _activeHash = null;
    activeTorrentFiles.clear();
    activeFileId.value = null;
    if (hash != null) {
      try {
        await _controller?.removeTorrent(hash);
      } catch (_) {}
    }
    if (!keepService) {
      await _setForegroundService(false);
    }
  }

  /// Stops the background TorrServer instance and frees resources/battery.
  Future<void> stop() async {
    cancelScheduledStop();
    await stopStream();
    try {
      await _controller?.stop();
    } catch (_) {}
    _controller = null;
    await _setForegroundService(false);
  }

  Future<TorrentInfo> _waitForMetadata(
    TorrServerController controller,
    String hash, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final deadline = DateTime.now().add(timeout);

    while (DateTime.now().isBefore(deadline)) {
      final info = await controller.getTorrent(hash);
      if (info.fileStats.isNotEmpty) return info;
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    throw Exception(
      "Timed out waiting for torrent metadata (${timeout.inSeconds}s)",
    );
  }

  Future<File> _downloadTorrentFile(String url) async {
    final dir = await getTemporaryDirectory();
    final file = File(
      p.join(dir.path, "${DateTime.now().millisecondsSinceEpoch}.torrent"),
    );

    final response = await _client.get(Uri.parse(url));
    await file.writeAsBytes(response.bodyBytes);

    return file;
  }

  @override
  String get id => "torrserver";

  @override
  String get name => "TorrServer";

  @override
  IconData get icon => Icons.extension;

  static const _owner = "ayman708-UX";
  static const _repo = "torrserver_flutter";
  static const _version = "v0.0.6";

  String get _versionKey => "${id}_version";
  String get _updateKey => "${id}_update";

  Future<Directory> get _directory async {
    final dir = await WeebVerseExtensionBridge.context.getDirectory(
      subPath: "bridge/torrserver",
      useSystemPath: true,
      useCustomPath: false,
    );

    if (dir == null) {
      throw Exception("Failed to get TorrServer directory");
    }

    await dir.create(recursive: true);

    return dir;
  }

  String get _binaryName =>
      Platform.isWindows ? "torrserver.exe" : "torrserver";

  Future<File> get _binaryFile async =>
      File(p.join((await _directory).path, _binaryName));

  /// Path to the installed binary, or null if not installed. Pass this as
  /// `customBinaryPath` to [TorrServerControllerSubprocess.start].
  Future<String?> get binaryPath async {
    if (Platform.isAndroid) {
      try {
        final nativePath = await const MethodChannel('weebverseRuntimeBridge')
            .invokeMethod<String>('getTorrServerBinaryPath');
        if (nativePath != null && await File(nativePath).exists()) {
          return nativePath;
        }
      } catch (_) {}
    }
    final file = await _binaryFile;
    if (!await file.exists()) {
      await _ensureBinaryReady();
    }
    return await file.exists() ? file.path : null;
  }

  Future<void> _ensureBinaryReady() async {
    final binary = await _binaryFile;
    if (await binary.exists()) {
      if (!Platform.isWindows) {
        try {
          await Process.run("chmod", ["755", binary.path]);
        } catch (_) {}
      }
      return;
    }

    final candidateAssets = <String>[
      "assets/runtime/$_archiveName",
    ];

    for (final assetPath in candidateAssets) {
      try {
        final byteData = await rootBundle.load(assetPath);
        final bytes = byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        );
        final archive = ZipDecoder().decodeBytes(bytes);
        final entry = archive.files.firstWhere(
          (f) =>
              f.isFile &&
              (p.basename(f.name) == _entryName ||
                  p.basename(f.name).startsWith("torrserver")),
          orElse: () =>
              throw Exception("$_entryName not found in $assetPath"),
        );
        await binary.parent.create(recursive: true);
        await binary.writeAsBytes(entry.content as List<int>);
        if (!Platform.isWindows) {
          try {
            await Process.run("chmod", ["755", binary.path]);
          } catch (_) {}
        }
        installed.value = true;
        setVal(_versionKey, _version);
        Logger.log("Extracted TorrServer from $assetPath", show: false);
        return;
      } catch (e) {
        Logger.log("Failed to extract TorrServer from $assetPath: $e", show: false);
      }
    }

    try {
      await install();
    } catch (e) {
      Logger.log("Failed to install TorrServer: $e", show: true);
    }
  }

  @override
  bool get isBuiltIn => true;

  @override
  Future<bool> isInstalled() async {
    final file = await _binaryFile;
    if (await file.exists()) return true;
    return true; // Built-in asset is automatically unpacked on demand
  }

  String get _archiveName {
    if (Platform.isWindows) {
      return "torrserver-windows-amd64.zip";
    }
    if (Platform.isMacOS) {
      final arch = _isArm ? "arm64" : "amd64";
      return "torrserver-darwin-$arch.tar.gz";
    }
    if (Platform.isLinux) {
      final arch = _isArm ? "arm64" : "amd64";
      return "torrserver-linux-$arch.tar.gz";
    }
    if (Platform.isAndroid) {
      return "torrserver-android-$_androidAbi.zip";
    }
    throw UnsupportedError(
      "TorrServerAddon only downloads for Windows/macOS/Linux/Android; "
      "iOS embeds its xcframework instead.",
    );
  }

  String get _entryName {
    if (Platform.isWindows) return "torrserver-windows-amd64.exe";
    if (Platform.isMacOS) {
      return "torrserver-darwin-${_isArm ? "arm64" : "amd64"}";
    }
    if (Platform.isAndroid) return "torrserver-android-$_androidAbi";
    return "torrserver-linux-${_isArm ? "arm64" : "amd64"}";
  }

  bool get _isArm =>
      Platform.version.toLowerCase().contains("arm") ||
      Platform.version.toLowerCase().contains("aarch64");

  /// Maps the running ABI to torrserver_flutter's own Android asset naming
  /// (`torrserver-android-{arm64,amd64,arm7,386}`).
  String get _androidAbi {
    switch (Abi.current()) {
      case Abi.androidArm64:
        return "arm64";
      case Abi.androidArm:
        return "arm7";
      case Abi.androidX64:
        return "amd64";
      case Abi.androidIA32:
        return "386";
      default:
        throw UnsupportedError("Unsupported Android ABI: ${Abi.current()}");
    }
  }

  @override
  Future<void> install() async {
    if (downloading.value) return;

    downloading.value = true;
    progress.value = 0;

    try {
      await _download();

      installed.value = true;
      hasUpdate.value = false;
      setVal(_versionKey, _version);

      Logger.log("Installed TorrServer", show: true);
    } finally {
      downloading.value = false;
    }
  }

  @override
  Future<void> uninstall() async {
    await _controller?.stop();
    _controller = null;
    _activeHash = null;

    final dir = await _directory;

    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }

    installed.value = false;
    hasUpdate.value = false;

    setVal(_versionKey, "");
    setVal(_updateKey, false);
  }

  @override
  Future<bool> checkForUpdate() async {
    if (!await isInstalled()) return false;
    if (Platform.isIOS) return false;

    final local = getVal<String>(_versionKey, defaultValue: "") ?? "";
    final update = _version != local;

    setVal(_updateKey, update);
    hasUpdate.value = update;
    return update;
  }

  @override
  Future<void> update() async {
    if (!await checkForUpdate()) return;
    await uninstall();
    await install();
  }

  Future<void> _download() async {
    final url =
        "https://github.com/$_owner/$_repo/releases/download/$_version/$_archiveName";

    final request = http.Request("GET", Uri.parse(url));
    final response = await _client.send(request);

    if (response.statusCode != 200) {
      throw Exception("Failed to download TorrServer (${response.statusCode})");
    }

    final dir = await _directory;
    final archiveFile = File(p.join(dir.path, _archiveName));

    final sink = archiveFile.openWrite();
    int received = 0;
    final total = response.contentLength ?? 0;

    await for (final chunk in response.stream) {
      sink.add(chunk);
      received += chunk.length;
      if (total > 0) {
        progress.value = received / total;
      }
    }

    await sink.flush();
    await sink.close();

    final bytes = await archiveFile.readAsBytes();
    final archive = _archiveName.endsWith(".zip")
        ? ZipDecoder().decodeBytes(bytes)
        : TarDecoder().decodeBytes(const GZipDecoder().decodeBytes(bytes));

    final entry = archive.files.firstWhere(
      (f) => f.isFile && p.basename(f.name) == _entryName,
      orElse: () => throw Exception("$_entryName not found in $_archiveName"),
    );

    final binary = await _binaryFile;
    await binary.writeAsBytes(entry.content as List<int>);
    await archiveFile.delete();

    if (!Platform.isWindows) {
      await Process.run("chmod", ["755", binary.path]);
    }

    progress.value = 1;
  }
}
