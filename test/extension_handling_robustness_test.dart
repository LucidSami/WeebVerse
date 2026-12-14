import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:weebverse_extension_bridge/Models/Source.dart';
import 'package:weebverse_extension_bridge/Services/Aniyomi/AniyomiAndroid/Models/Source.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamAndroid/CloudStreamExtensions.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamAndroid/Models/CloudStreamSource.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamDesktop/CloudStreamDesktopExtensions.dart';
import 'package:weebverse_extension_bridge/Services/CloudStream/CloudStreamDesktop/Models/Source.dart';
import 'package:weebverse_extension_bridge/Services/LnReader/Manifest.dart';
import 'package:weebverse_extension_bridge/Services/LnReader/Models/Source.dart';
import 'package:weebverse_extension_bridge/Services/Mangayomi/Eval/dart/model/m_bridge.dart';
import 'package:weebverse_extension_bridge/Services/Mangayomi/Models/Source.dart';
import 'package:weebverse_extension_bridge/Services/Mangayomi/Util/extension_preferences_providers.dart';
import 'package:weebverse_extension_bridge/Services/Shared/TachiyomiRepo.dart';

List<int> _encodeVarint(int value) {
  final out = <int>[];
  var v = value;
  while (true) {
    final byte = v & 0x7f;
    v >>= 7;
    if (v == 0) {
      out.add(byte);
      break;
    }
    out.add(byte | 0x80);
  }
  return out;
}

List<int> _encodeLenField(int field, List<int> payload) => [
  ..._encodeVarint((field << 3) | 2),
  ..._encodeVarint(payload.length),
  ...payload,
];

List<int> _encodeStringField(int field, String value) =>
    _encodeLenField(field, utf8.encode(value));

void main() {
  group('TachiyomiRepo Index & Protobuf Parsing', () {
    test('strips /index.json suffix when deriving baseIconUrl', () {
      final jsonBody = jsonEncode([
        {
          'name': 'Aniyomi: TestSource',
          'pkg': 'eu.kanade.tachiyomi.animeextension.en.test',
          'apk': 'test-v16.1.apk',
          'lang': 'en',
          'version': '16.1',
          'nsfw': 0,
          'sources': [
            {'name': 'TestSource', 'id': '123', 'lang': 'en', 'baseUrl': 'https://example.com'},
          ],
        },
      ]);

      final parsed = parseTachiyomiRepoIndex<ASource>(
        body: jsonBody,
        repoUrl: 'https://example.com/repo/index.json',
        targetType: ItemType.anime,
        prefixes: const {'Aniyomi: ': ItemType.anime},
        factory: (e) => ASource(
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
        ),
      );

      expect(parsed.length, 1);
      expect(parsed.first.iconUrl,
          'https://example.com/repo/icon/eu.kanade.tachiyomi.animeextension.en.test.png');
    });

    test('parses bare redirected ExtensionList protobuf and resolves relative URLs', () {
      final resMsg = [
        ..._encodeStringField(1, 'apk/anime.apk'),
        ..._encodeStringField(2, 'icon/anime.png'),
        ..._encodeStringField(501, 'jar/anime.jar'),
      ];
      final extMsg = [
        ..._encodeStringField(1, 'TestExt'),
        ..._encodeStringField(2, 'eu.kanade.tachiyomi.animeextension.en.testext'),
        ..._encodeLenField(3, resMsg),
        ..._encodeStringField(6, '16.5'),
      ];
      // Bare ExtensionList (no field 101 NetworkExtensionStore wrapper)
      final bareExtensionList = Uint8List.fromList(gzip.encode(_encodeLenField(1, extMsg)));

      final parsed = parseTachiyomiPbIndex<ASource>(
        body: bareExtensionList,
        repoUrl: 'https://cdn.example.org/ext/index.pb',
        targetType: ItemType.anime,
        factory: (e) => ASource(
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
        ),
      );

      expect(parsed.length, 1);
      expect(parsed.first.apkUrlOverride, 'https://cdn.example.org/ext/apk/anime.apk');
      expect(parsed.first.iconUrl, 'https://cdn.example.org/ext/icon/anime.png');
      expect(parsed.first.jarUrl, 'https://cdn.example.org/ext/jar/anime.jar');
    });
  });

  group('LNReader Manifest Normalization', () {
    test('resolves relative URLs, normalizes language names, and parses NSFW flag', () {
      final body = jsonEncode([
        {
          'id': 'novel-1',
          'name': 'Novel One',
          'site': '/site',
          'lang': 'English',
          'version': '2.0.0',
          'url': 'plugins/novel1.js',
          'iconUrl': 'icons/novel1.png',
          'customCSS': 'css/novel1.css',
          'nsfw': true,
        },
      ]);

      final list = parseLnReaderManifest(
        body,
        'https://example.org/ln/plugins.min.json',
      );
      expect(list.length, 1);
      final s = list.first as LSource;
      expect(s.lang, 'en');
      expect(s.isNsfw, isTrue);
      expect(s.baseUrl, 'https://example.org/site');
      expect(s.sourceCodeUrl, 'https://example.org/ln/plugins/novel1.js');
      expect(s.iconUrl, 'https://example.org/ln/icons/novel1.png');
      expect(s.customCssUrl, 'https://example.org/ln/css/novel1.css');
    });
  });

  group('Mangayomi Bridge & Source Robustness', () {
    test('parseDates handles digitless relative dates like "moments ago" without throwing', () {
      final result = MBridge.parseDates(['moments ago', 'today'], '', 'en_US');
      expect(result.length, 2);
      expect(int.tryParse(result[0].toString()), isNotNull);
      expect(int.tryParse(result[1].toString()), isNotNull);
    });

    test('Source and MSource safely parse string/out-of-range enums and non-numeric IDs', () {
      final s1 = Source.fromJson({'id': 'uuid-abc', 'itemType': 99, 'isManga': false});
      expect(s1.itemType, ItemType.anime);

      final s2 = Source.fromJson({'id': 42, 'itemType': 'novel'});
      expect(s2.itemType, ItemType.novel);

      final m1 = MSource.fromJson({
        'id': 'alpha-id',
        'itemType': 'manga',
        'sourceCodeLanguage': 'javascript',
      });
      expect(m1.sourceCodeLanguage, SourceCodeLanguage.javascript);

      expect(extractSourceId('alpha-id') != extractSourceId('beta-id'), isTrue);
      expect(extractSourceId('alpha-id') > 0, isTrue);
    });
  });

  group('CloudStream detectUpdates Mutable Copy Regression', () {
    test('detectUpdates can mutate unmodifiable installed lists repeatedly without UnsupportedError', () {
      final desktop = CloudStreamDesktopExtensions();
      desktop.anime.installed.value = List.unmodifiable([
        CdSource(id: 'anizone', name: 'AniZone', version: '1', itemType: ItemType.anime),
      ]);
      final availDesktop = [
        CdSource(
          id: 'anizone',
          name: 'AniZone',
          version: '2',
          pluginUrl: 'https://example.com/anizone.cs3',
          itemType: ItemType.anime,
        ),
      ];

      expect(() {
        desktop.detectUpdates(availDesktop, ItemType.anime);
        desktop.detectUpdates(availDesktop, ItemType.anime);
      }, returnsNormally);
      expect((desktop.anime.installed.value.first as CdSource).hasUpdate, isTrue);

      final android = CloudStreamExtensions();
      android.anime.installed.value = List.unmodifiable([
        CSource(id: 'anizone', name: 'AniZone', version: '1', itemType: ItemType.anime),
      ]);
      final availAndroid = [
        CSource(
          id: 'anizone',
          name: 'AniZone',
          version: '2',
          pluginUrl: 'https://example.com/anizone.cs3',
          itemType: ItemType.anime,
        ),
      ];

      expect(() {
        android.detectUpdates(availAndroid, ItemType.anime);
        android.detectUpdates(availAndroid, ItemType.anime);
      }, returnsNormally);
      expect((android.anime.installed.value.first as CSource).hasUpdate, isTrue);
    });
  });
}
