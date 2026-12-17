import 'dart:async';
import 'dart:convert';

import 'package:flutter_qjs/flutter_qjs.dart';

import '../../Extensions/SourceMethods.dart';
import '../../Logger.dart';
import '../../Models/DEpisode.dart';
import '../../Models/DMedia.dart';
import '../../Models/Page.dart';
import '../../Models/Pages.dart';
import '../../Models/SourcePreference.dart';
import '../../Models/Video.dart';
import '../../NetworkClient.dart';
import 'Js/Cheerio.dart';
import 'Js/HtmlParser.dart';
import 'Js/HttpClient.dart';
import 'Js/Libs.dart';
import 'Js/Polyfills.dart';
import 'Js/Storage.dart';
import 'Models/NovelModels.dart';
import 'Models/Source.dart';

/// Runs a single LNReader plugin (`source.sourceCode`) in its own QuickJS
/// runtime and maps its output onto the bridge's [SourceMethods] surface.
///
/// LNReader is novel-only: [getPageList] / [getVideoList] are stubs and chapter
/// bodies come back from [getNovelContent] as an HTML string.
class LnReaderSourceMethods extends SourceMethods {
  @override
  final LSource source;

  static const int _cacheLimit = 6;
  static final Map<String, LnReaderSourceMethods> _cache = {};

  LnReaderSourceMethods(this.source) {
    _live.add(this);
  }

  static LnReaderSourceMethods forSource(LSource source) {
    final key = source.id;
    if (key == null || key.isEmpty) {
      return LnReaderSourceMethods(source);
    }
    final existing = _cache.remove(key);
    if (existing != null &&
        existing.source.sourceCode == source.sourceCode &&
        existing.source.version == source.version) {
      _cache[key] = existing;
      return existing;
    }
    existing?.dispose();
    final created = LnReaderSourceMethods(source);
    _cache[key] = created;
    if (_cache.length > _cacheLimit) {
      _cache.remove(_cache.keys.first)?.dispose();
    }
    return created;
  }

  static void invalidate(String? sourceId) {
    if (sourceId == null || sourceId.isEmpty) return;
    _cache.remove(sourceId)?.dispose();
  }

  /// Every live instance, so [LnReaderExtensions.dispose] can free the runtimes.
  static final Set<LnReaderSourceMethods> _live = {};

  static void disposeAll() {
    _cache.clear();
    for (final m in _live.toList()) {
      m.dispose();
    }
  }

  JavascriptRuntime? _runtime;
  JsCheerio? _cheerio;
  Completer<void>? _initCompleter;
  Future<void> _jsQueue = Future.value();
  int _inFlight = 0;
  bool _pendingDispose = false;
  bool _disposed = false;

  Future<T> _enqueue<T>(Future<T> Function() action) {
    if (_disposed || _pendingDispose) {
      return Future<T>.error(
        StateError('LnReaderSourceMethods for ${source.name} is disposed'),
      );
    }
    final completer = Completer<T>();
    _jsQueue = _jsQueue.then((_) async {
      _inFlight++;
      try {
        if (_disposed) {
          throw StateError('LnReaderSourceMethods for ${source.name} is disposed');
        }
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      } finally {
        _inFlight--;
        if (_pendingDispose && _inFlight <= 0 && !_disposed) {
          _disposeNow();
        }
      }
    });
    return completer.future;
  }

  Future<void> _ensureInit() {
    final existing = _initCompleter;
    if (existing != null) return existing.future;

    final completer = _initCompleter = Completer<void>();
    _doInit().then(completer.complete).catchError((Object e, StackTrace s) {
      _initCompleter = null;
      completer.completeError(e, s);
    });
    return completer.future;
  }

  Future<void> _doInit() async {
    var code = source.sourceCode ?? '';
    if (code.isEmpty && (source.sourceCodeUrl?.isNotEmpty ?? false)) {
      final res = await MClient.init().get(Uri.parse(source.sourceCodeUrl!));
      if (res.statusCode != 200) {
        throw Exception(
          'Failed to fetch plugin from ${source.sourceCodeUrl}: '
          '${res.statusCode}',
        );
      }
      code = res.body;
    }
    if (code.isEmpty) {
      throw Exception('No plugin code available for ${source.name}');
    }

    final runtime = QuickJsRuntime2(stackSize: 1024 * 1024 * 4);
    try {
      runtime.enableHandlePromises();

      runtime.evaluate('''
module={},exports=Function("return this")(),Object.defineProperties(module,{namespace:{set:function(a){exports=a}},exports:{set:function(a){for(var b in a)a.hasOwnProperty(b)&&(exports[b]=a[b])},get:function(){return exports}}});
''');

      JsPolyfills(runtime).init();
      JsHttpClient(runtime, baseUrl: source.baseUrl).init();
      JsLibs(runtime).init();
      JsHtmlParser(runtime).init();
      _cheerio = JsCheerio(runtime)..init();
      JsStorage(runtime, sourceId: source.id ?? source.name ?? 'lnreader').init();

      runtime.evaluate('''
const require = (package) => {
  switch (package) {
    case "htmlparser2":
        return {Parser: Parser};
    case "cheerio":
        return {load: load};
    case "dayjs":
        return globalThis.dayjs || module.exports.dayjs;
    case "urlencode":
        return {encode: urlencode, decode: urldecode};
    case "@libs/fetch":
        return {
          fetchApi: fetchApi,
          fetchText: fetchText,
          fetchProto: fetchProto,
          fetchViaWebview: fetchViaWebview
        };
    case "@libs/pluginError":
        return {
          PluginError: PluginError,
          createPluginError: createPluginError,
          httpError: httpError,
          checkResponse: checkResponse,
          isChallengeHtml: isChallengeHtml,
          assertNoChallenge: assertNoChallenge,
          isPluginError: isPluginError
        };
    case "@libs/novelStatus":
        return {NovelStatus: NovelStatus};
    case "@libs/isAbsoluteUrl":
        return {isUrlAbsolute: isUrlAbsolute};
    case "@libs/filterInputs":
        return {
          FilterTypes: FilterTypes,
          isPickerValue: isPickerValue,
          isCheckboxValue: isCheckboxValue,
          isSwitchValue: isSwitchValue,
          isTextValue: isTextValue,
          isXCheckboxValue: isXCheckboxValue
        };
    case "@libs/defaultCover":
        return {defaultCover: 'https://raw.githubusercontent.com/LNReader/lnreader-plugins/refs/heads/master/public/static/coverNotAvailable.webp'};
    case "@libs/storage":
        return {storage: storage, localStorage: localStorage, sessionStorage: sessionStorage};
    case "@libs/aes":
        return {
          gcm: function(key, nonce) {
            return {
              encrypt: function(p) { return p; },
              decrypt: function(c) { return c; }
            };
          }
        };
    case "@libs/utils":
    case "@/lib/utils":
        return {
          utf8ToBytes: (s) => Array.from(new TextEncoder().encode(s)),
          bytesToUtf8: (b) => new TextDecoder().decode(new Uint8Array(b))
        };
    case "@libs/parseDate":
        return {
          parseDate: function(d) {
            try {
              var dj = globalThis.dayjs || module.exports.dayjs;
              return dj ? dj(d).format('LL') : String(d);
            } catch(e) {
              return String(d);
            }
          }
        };
    case "lodash-es/reverse":
        return function(arr) { return arr ? arr.slice().reverse() : []; };
    case "lodash-es/uniqBy":
        return function(arr, key) {
          if (!arr) return [];
          var seen = new Set();
          return arr.filter(function(item) {
            var k = typeof key === 'function' ? key(item) : item[key];
            if (seen.has(k)) return false;
            seen.add(k);
            return true;
          });
        };
    case "lodash-es/filter":
        return function(arr, fn) { return arr ? arr.filter(fn) : []; };
    case "lodash-es/map":
        return function(arr, fn) { return arr ? arr.map(fn) : []; };
    default:
        return {};
  }
};
''');

      final evalRes = runtime.evaluate('''
$code
var pluginInstance = module.exports.default || module.exports || exports.default || exports;
if (typeof pluginInstance === 'function') {
  try {
    pluginInstance = new pluginInstance();
  } catch (e) {}
}
globalThis.extension = pluginInstance;
var extension = pluginInstance;
''');
      if (evalRes.isError) {
        throw Exception(
          'Failed to initialize LNReader plugin ${source.name}: ${evalRes.stringResult}',
        );
      }

      _runtime = runtime;
    } catch (_) {
      try {
        _cheerio?.dispose();
      } catch (_) {}
      _cheerio = null;
      try {
        runtime.dispose();
      } catch (_) {}
      rethrow;
    }
  }

  // --- raw plugin calls -----------------------------------------------------

  Future<dynamic> _callAsync(String expr) {
    return _enqueue(() async {
      await _ensureInit();
      final asyncResult = await _runtime!.evaluateAsync(
        'jsonStringify(() => extension.$expr)',
      );
      if (asyncResult.isError) {
        throw Exception(
          'LNReader JS async call failed ($expr): ${asyncResult.stringResult}',
        );
      }
      final promised = await _runtime!.handlePromise(asyncResult);
      if (promised.isError) {
        throw Exception(
          'LNReader promise rejected ($expr): ${promised.stringResult}',
        );
      }
      if (promised.stringResult.isEmpty ||
          promised.stringResult == 'undefined') {
        return null;
      }
      return jsonDecode(promised.stringResult);
    });
  }

  T _call<T>(String expr, T fallback) {
    if (_runtime == null) return fallback;
    try {
      final res = _runtime!.evaluate('JSON.stringify(extension.$expr)');
      if (res.isError ||
          res.stringResult.isEmpty ||
          res.stringResult == 'undefined') {
        return fallback;
      }
      return jsonDecode(res.stringResult) as T;
    } catch (_) {
      return fallback;
    }
  }

  // --- SourceMethods ------------------------------------------------------

  String? _resolveCoverUrl(String? cover) {
    if (cover == null || cover.isEmpty || cover.startsWith('http')) {
      return cover;
    }
    final base = source.baseUrl?.replaceAll(RegExp(r'/+$'), '');
    final path = cover.replaceAll(RegExp(r'^/+'), '');
    if (base != null && base.isNotEmpty) {
      return '$base/$path';
    }
    return cover;
  }

  List<DMedia> _toMediaList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => NovelItem.fromJson(Map<String, dynamic>.from(e)))
        .map((n) => DMedia(
              title: n.name,
              url: n.path,
              cover: _resolveCoverUrl(n.cover),
            ))
        .toList();
  }

  Future<Pages> _popular(int page, {required bool latest}) async {
    final raw = await _callAsync(
      'popularNovels($page, {showLatestNovels: $latest, '
      'filters: extension.filters})',
    );
    final list = _toMediaList(raw);
    return Pages(list: list, hasNextPage: list.isNotEmpty);
  }

  @override
  Future<Pages> getPopular(int page) => _popular(page, latest: false);

  @override
  Future<Pages> getLatestUpdates(int page) => _popular(page, latest: true);

  static bool _isCloudflareError(Object error) {
    final msg = error.toString();
    final lower = msg.toLowerCase();
    return msg.contains('CLOUDFLARE_CHALLENGE') ||
        lower.contains('cloudflare') ||
        msg.contains('403') ||
        msg.contains('503');
  }

  @override
  Future<Pages> search(String query, int page, List<dynamic> filters) async {
    try {
      final raw = await _callAsync('searchNovels(${jsonEncode(query)}, $page)');
      final list = _toMediaList(raw);
      return Pages(list: list, hasNextPage: list.isNotEmpty);
    } catch (e) {
      if (_isCloudflareError(e)) {
        rethrow;
      }
      Logger.log('LNReader searchNovels failed: $e, falling back to popularNovels');
      try {
        final raw = await _callAsync(
          'popularNovels($page, {showLatestNovels: false, '
          'filters: extension.filters})',
        );
        final list = _toMediaList(raw);
        final filtered = list
            .where((m) =>
                m.title?.toLowerCase().contains(query.toLowerCase()) ?? false)
            .toList();
        return Pages(list: filtered, hasNextPage: list.isNotEmpty);
      } catch (e2) {
        if (_isCloudflareError(e2)) {
          rethrow;
        }
        Logger.log('LNReader popularNovels fallback failed: $e2');
        return Pages(list: [], hasNextPage: false);
      }
    }
  }

  @override
  Future<DMedia> getDetail(DMedia media) async {
    final novelRaw = await _callAsync('parseNovel(${jsonEncode(media.url)})');
    final novel = SourceNovel.fromJson(
      novelRaw is Map
          ? Map<String, dynamic>.from(novelRaw)
          : <String, dynamic>{},
      fallbackPath: media.url,
    );
    final effectivePath =
        novel.path.isNotEmpty ? novel.path : (media.url ?? '');

    var chapters = novel.chapters ?? const <ChapterItem>[];

    // Paginated chapter lists: batch parsePage(path, page) up to 200 pages
    // (5 pages concurrently per batch).
    final int totalPages = novel.totalPages.clamp(1, 200);
    if (totalPages > 1 || chapters.isEmpty) {
      final allChapters = <ChapterItem>[...chapters];
      final seenPaths = <String>{
        for (final c in chapters) c.path,
      };
      final pendingPages = <int>[
        for (int page = 1; page <= totalPages; page++)
          if (!(page == 1 && chapters.isNotEmpty)) page,
      ];

      for (int i = 0; i < pendingPages.length; i += 5) {
        final batch = pendingPages.skip(i).take(5).toList();
        final batchResults = await Future.wait(
          batch.map((page) async {
            try {
              final pageRaw = await _callAsync(
                'parsePage(${jsonEncode(effectivePath)}, "$page")',
              );
              if (pageRaw is! Map) return const <ChapterItem>[];
              return SourcePage.fromJson(
                Map<String, dynamic>.from(pageRaw),
              ).chapters;
            } catch (e) {
              Logger.log('LNReader parsePage($page) failed: $e');
              return const <ChapterItem>[];
            }
          }),
        );
        var batchAdded = 0;
        for (final pageChapters in batchResults) {
          for (final c in pageChapters) {
            if (seenPaths.add(c.path)) {
              allChapters.add(c);
              batchAdded++;
            }
          }
        }
        if (batchAdded == 0) break;
      }
      chapters = allChapters;
    }

    final episodes = <DEpisode>[];
    for (final c in chapters) {
      String epNum = '';
      if (c.chapterNumber != null) {
        final n = c.chapterNumber!;
        epNum = n == n.roundToDouble()
            ? n.toInt().toString()
            : n.toStringAsFixed(2);
      }
      episodes.add(
        DEpisode(
          name: c.name,
          url: c.path,
          episodeNumber: epNum,
          dateUpload: _releaseToMillis(c.releaseTime),
          scanlator: c.scanlator,
        ),
      );
    }

    return DMedia(
      title: novel.name.isNotEmpty ? novel.name : media.title,
      url: effectivePath,
      cover: _resolveCoverUrl(novel.cover ?? media.cover),
      description: novel.summary,
      author: novel.author,
      artist: novel.artist,
      genre: novel.genres
          ?.split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      episodes: episodes.reversed.toList(),
    );
  }

  static String _releaseToMillis(String? release) {
    if (release == null || release.trim().isEmpty) {
      return '';
    }
    final trimmed = release.trim();
    return DateTime.tryParse(trimmed)?.millisecondsSinceEpoch.toString() ??
        int.tryParse(trimmed)?.toString() ??
        trimmed;
  }

  @override
  Future<String?> getNovelContent(DEpisode episode) async {
    try {
      return await _enqueue(() async {
        await _ensureInit();
        final asyncRes = await _runtime!.evaluateAsync(
          'jsonStringify(() => extension.parseChapter('
          '${jsonEncode(episode.url ?? '')}))',
        );
        if (asyncRes.isError) {
          throw Exception('LNReader parseChapter async error: ${asyncRes.stringResult}');
        }
        final res = await _runtime!.handlePromise(asyncRes);
        if (res.isError) {
          throw Exception('LNReader parseChapter promise error: ${res.stringResult}');
        }
        if (res.stringResult.isEmpty || res.stringResult == 'undefined') {
          return null;
        }
        final decoded = jsonDecode(res.stringResult);
        return decoded is String ? decoded : decoded?.toString();
      });
    } catch (e) {
      if (_isCloudflareError(e)) {
        rethrow;
      }
      Logger.log('LNReader parseChapter failed: $e');
      return null;
    }
  }

  @override
  Future<List<PageUrl>> getPageList(DEpisode episode) async => const [];

  @override
  Future<List<Video>> getVideoList(DEpisode episode) async => const [];

  @override
  Future<List<SourcePreference>> getPreference() async {
    try {
      await _ensureInit();
      final raw = _call<dynamic>('pluginSettings', null);
      if (raw is! Map) return const [];

      final prefs = <SourcePreference>[];
      raw.forEach((key, value) {
        if (value is! Map) return;
        final label = value['label']?.toString() ?? key.toString();
        final type = value['type']?.toString() ?? 'Text';
        final current = value['value'];

        switch (type) {
          case 'Switch':
            prefs.add(
              SourcePreference(
                key: key.toString(),
                type: 'switch',
                switchPreferenceCompat: SwitchPreferenceCompat(
                  title: label,
                  value: current == true,
                ),
              ),
            );
            break;
          case 'Select':
            final options = (value['options'] as List?) ?? const [];
            final entries = <String>[];
            final entryValues = <String>[];
            for (final o in options) {
              if (o is Map) {
                entries.add(o['label']?.toString() ?? '');
                entryValues.add(o['value']?.toString() ?? '');
              } else if (o != null) {
                final text = o.toString();
                entries.add(text);
                entryValues.add(text);
              }
            }
            prefs.add(
              SourcePreference(
                key: key.toString(),
                type: 'list',
                listPreference: ListPreference(
                  title: label,
                  value: current?.toString(),
                  entries: entries,
                  entryValues: entryValues,
                ),
              ),
            );
            break;
          default:
            prefs.add(
              SourcePreference(
                key: key.toString(),
                type: 'text',
                editTextPreference: EditTextPreference(
                  title: label,
                  value: current?.toString(),
                ),
              ),
            );
        }
      });
      return prefs;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async {
    final key = pref.key;
    if (key == null) return false;
    try {
      return await _enqueue(() async {
        await _ensureInit();
        final res = _runtime!.evaluate(
          'storage.set(${jsonEncode(key)}, ${jsonEncode(value)})',
        );
        if (res.isError) {
          throw Exception(res.stringResult);
        }
        return true;
      });
    } catch (e) {
      Logger.log('LNReader setPreference failed: $e');
      return false;
    }
  }

  void dispose() {
    _live.remove(this);
    final key = source.id;
    if (key != null && _cache[key] == this) {
      _cache.remove(key);
    }
    if (_inFlight > 0) {
      _pendingDispose = true;
      return;
    }
    _disposeNow();
  }

  void _disposeNow() {
    if (_disposed) return;
    _disposed = true;
    _pendingDispose = false;
    try {
      _cheerio?.dispose();
    } catch (_) {}
    _cheerio = null;
    try {
      _runtime?.dispose();
    } catch (_) {}
    _runtime = null;
    _initCompleter = null;
  }
}
