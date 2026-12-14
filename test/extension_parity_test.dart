import 'dart:convert';
import 'dart:typed_data';

import 'package:weebverse_extension_bridge/Engines/TorrentEngine/TorrServerAddon.dart';
import 'package:weebverse_extension_bridge/Models/DMedia.dart';
import 'package:weebverse_extension_bridge/Models/Source.dart';
import 'package:weebverse_extension_bridge/Models/Video.dart';
import 'package:weebverse_extension_bridge/Services/Shared/TachiyomiRepo.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Extension parity & torrent lifecycle checks', () {
    test('normalizeHeaders appends trailing slash only to bare origins', () {
      final result = normalizeHeaders({
        'Referer': 'https://example.com',
      });
      expect(result?['Referer'], equals('https://example.com/'));

      final withPathAndQuery = normalizeHeaders({
        'referer': 'https://embed.site/v/123?k=abc',
      });
      expect(
        withPathAndQuery?['referer'],
        equals('https://embed.site/v/123?k=abc'),
      );
    });

    test('TachiyomiRepo handles .pb.gz, index.json, AniZen prefix, and boolean isNsfw', () {
      expect(
        tachiyomiIndexUrl('https://repo.example/index.pb.gz'),
        equals('https://repo.example/index.pb.gz'),
      );
      expect(
        tachiyomiIndexUrl('https://repo.example/index.json'),
        equals('https://repo.example/index.json'),
      );
      expect(
        tachiyomiIndexFormat('https://repo.example/index.pb.gz'),
        equals(RepoIndexFormat.protobuf),
      );

      final jsonBody = jsonEncode([
        {
          'name': 'AniZen: Sample Anime',
          'pkg': 'eu.kanade.tachiyomi.animeextension.en.sample',
          'apk': 'sample.apk',
          'lang': 'en',
          'version': '1.2.3',
          'isNsfw': true,
          'sources': [
            {'id': '12345'}
          ],
        }
      ]);
      final parsed = parseTachiyomiIndexBytes<Source>(
        Uint8List.fromList(utf8.encode(jsonBody)),
        'https://repo.example/index.json',
        ItemType.anime,
        prefixes: const {
          'Aniyomi: ': ItemType.anime,
          'AniZen: ': ItemType.anime,
          'Tachiyomi: ': ItemType.manga,
        },
        factory: (entry) => Source(
          id: entry.id,
          name: entry.name,
          lang: entry.lang,
          version: entry.version,
          isNsfw: entry.isNsfw,
          itemType: entry.itemType,
        ),
      );

      expect(parsed.length, equals(1));
      expect(parsed.first.name, equals('Sample Anime'));
      expect(parsed.first.isNsfw, isTrue);
    });

    test('DMedia.fromCs and DEpisode.fromCs preserve episodeGroup and keep JSON url intact', () {
      final media = DMedia.fromCs({
        'title': 'Frieren',
        'url': 'https://provider.site/frieren',
        'episodes': [
          {
            'name': 'Episode 2',
            'episode': 2,
            'url': '{"id":"ep2"}',
            'extraData': {'episodeGroup': 'Dub'},
          },
          {
            'name': 'Episode 1',
            'episode': 1,
            'url': '{"id":"ep1"}',
            'extraData': {'episodeGroup': 'Sub'},
          },
        ],
      });

      expect(media.episodes?.length, equals(2));
      expect(media.episodes?.first.episodeNumber, equals('1'));
      expect(media.episodes?.first.scanlator, equals('Sub'));
      expect(media.episodes?.last.scanlator, equals('Dub'));

      final decodedEp1 = jsonDecode(media.episodes!.first.url!) as Map<String, dynamic>;
      expect(decodedEp1.containsKey('title'), isFalse);
      expect(decodedEp1['id'], equals('ep1'));
    });

    test('TorrServerAddon.isRunning is false initially before streaming starts', () {
      final addon = TorrServerAddon();
      expect(addon.isRunning, isFalse);
      expect(addon.activeHash, isNull);
    });
  });
}
