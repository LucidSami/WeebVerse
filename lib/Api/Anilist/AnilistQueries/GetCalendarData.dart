part of '../AnilistQueries.dart';

extension on AnilistQueries {
  Future<List<Media>> _getCalendarData({bool force = false}) async {
    final bucket = DateTime.now().millisecondsSinceEpoch ~/ (1000 * 3600);
    final cacheKey = 'anilist_calendar_${Anilist.adult}_$bucket';
    if (!force) {
      final cached = ApiCacheManager.instance.get<List<dynamic>>(cacheKey);
      if (cached != null) {
        try {
          return cached
              .whereType<Map<String, dynamic>>()
              .map((m) => Media.fromJson(m))
              .toList();
        } catch (_) {}
      }
    }

    int page = 1;
    List<Media> mediaList = [];

    Future<Page?> execute(int page) async =>
        (await executeQuery<PageResponse>(_queryCalendar(page), force: force))
            ?.data
            ?.page;

    Page? result;
    do {
      result = await execute(page);
      if (result != null && result.airingSchedules != null) {
        List<Media> process(Map<String, dynamic> params) {
          var result = params['page'] as Page;
          var adult = params['adult'] as bool;
          return result.airingSchedules!
              .where((m) =>
                  m.media != null &&
                  m.media!.countryOfOrigin == "JP" &&
                  (!adult || m.media!.isAdult == false))
              .map((j) {
            final mediaItem = Media.mediaData(j.media!);
            mediaItem.relation = "${j.episode},${j.airingAt}";
            return mediaItem;
          }).toList();
        }

        mediaList.addAll(
            await compute(process, {'page': result, 'adult': Anilist.adult}));
        page++;
      }
    } while (result?.pageInfo?.hasNextPage == true);

    final ordered = mediaList.reversed.toList();
    if (ordered.isNotEmpty) {
      try {
        ApiCacheManager.instance.set(
          cacheKey,
          ordered.map((m) => m.toJson()).toList(),
          ttl: const Duration(minutes: 15),
        );
      } catch (_) {}
    }
    return ordered;
  }

  String _queryCalendar(int page) {
    final int curr = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return '''{
      Page(page: $page, perPage: 50) {
        pageInfo {
          hasNextPage
          total
        }
        airingSchedules(
          airingAt_greater: ${curr - 86400},
          airingAt_lesser: ${curr + (86400 * 6)},
          sort: TIME_DESC
        ) {
          episode
          airingAt
          media {
            id
            idMal
            status
            chapters
            episodes
            nextAiringEpisode { episode }
            isAdult
            type
            meanScore
            isFavourite
            format
            bannerImage
            countryOfOrigin
            coverImage { large }
            title {
              english
              romaji
              userPreferred
            }
            mediaListEntry {
              progress
              private
              score(format: POINT_100)
              status
            }
          }
        }
      }
    }''';
  }
}
