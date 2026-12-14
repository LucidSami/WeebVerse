part of '../AnilistQueries.dart';

extension on AnilistQueries {
  Future<Map<String, List<Media>>> _getAnimeList({bool force = false}) async {
    final cacheKey = AnilistQueries.animePageCacheKey;
    final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(cacheKey);
    Map<String, List<Media>>? cachedMap;
    if (cached != null) {
      try {
        cachedMap = MediaMapWrapper.fromJson(cached).mediaMap;
        if (!force && cachedMap.values.any((items) => items.isNotEmpty)) return cachedMap;
      } catch (_) {}
    }

    final list = <String, List<Media>>{};

    final animeLayoutMap = loadData(PrefName.anilistAnimeLayout);
    final useUserToken = Anilist.token.value.isNotEmpty && (loadData(PrefName.includeAnimeList) == true);
    final animeList =
        await executeQuery<AnimeListResponse>(_queryAnimeList(), force: force, useToken: useUserToken);
    Map<String, Future<void> Function()> returnMap = {
      'Recent Updates': () async => list["recentUpdates"] =
          await _filterRecentUpdates(animeList?.data?.recentUpdates),
      'Trending Movies': () async => list["trendingMovies"] =
          await _mediaList(animeList?.data?.trendingMovies),
      'Top Rated Series': () async => list["topRatedSeries"] =
          await _mediaList(animeList?.data?.topRatedSeries),
      'Most Favourite Series': () async => list["mostFavSeries"] =
          await _mediaList(animeList?.data?.mostFavSeries),
    };
    final List<Future<void> Function()> tasks = [
      ...animeLayoutMap.entries
          .where((entry) => entry.value && returnMap.containsKey(entry.key))
          .map((entry) => returnMap[entry.key]!),
      () async => list["popularAnime"] =
          await _mediaList(animeList?.data?.popularAnime),
      () async => list["trendingAnime"] =
          await _mediaList(animeList?.data?.trendingAnime),
    ];
    await Future.wait(tasks.map((task) => task()));
    if (list.values.any((items) => items.isNotEmpty)) {
      try {
        ApiCacheManager.instance.set(
          cacheKey,
          MediaMapWrapper(mediaMap: list).toJson(),
          ttl: const Duration(minutes: 15),
        );
      } catch (_) {}
    } else if (cachedMap != null && cachedMap.values.any((items) => items.isNotEmpty)) {
      return cachedMap;
    }
    return list;
  }

  Future<Map<String, List<Media>>> _getMangaList({bool force = false}) async {
    final cacheKey = AnilistQueries.mangaPageCacheKey;
    final cached = ApiCacheManager.instance.get<Map<String, dynamic>>(cacheKey);
    Map<String, List<Media>>? cachedMap;
    if (cached != null) {
      try {
        cachedMap = MediaMapWrapper.fromJson(cached).mediaMap;
        if (!force && cachedMap.values.any((items) => items.isNotEmpty)) return cachedMap;
      } catch (_) {}
    }

    final list = <String, List<Media>>{};
    final mangaLayoutMap = loadData(PrefName.anilistMangaLayout);
    final useUserToken = Anilist.token.value.isNotEmpty && (loadData(PrefName.includeMangaList) == true);
    final mangaList =
        await executeQuery<MangaListResponse>(_queryMangaList(), force: force, useToken: useUserToken);

    Map<String, Future<void> Function()> returnMap = {
      'Trending Manhwa': () async => list["trendingManhwa"] =
          await _mediaList(mangaList?.data?.trendingManhwa),
      'Trending Novels': () async => list["trendingNovel"] =
          await _mediaList(mangaList?.data?.trendingNovel),
      'Top Rated Manga': () async =>
          list["topRated"] = await _mediaList(mangaList?.data?.topRated),
      'Most Favourite Manga': () async =>
          list["mostFav"] = await _mediaList(mangaList?.data?.mostFav),
    };
    final List<Future<void> Function()> tasks = [
      ...mangaLayoutMap.entries
          .where((entry) => entry.value && returnMap.containsKey(entry.key))
          .map((entry) => returnMap[entry.key]!),
      () async => list["popularManga"] =
          await _mediaList(mangaList?.data?.popularManga),
      () async =>
          list["trending"] = await _mediaList(mangaList?.data?.trending),
    ];
    await Future.wait(tasks.map((task) => task()));

    if (list.values.any((items) => items.isNotEmpty)) {
      try {
        ApiCacheManager.instance.set(
          cacheKey,
          MediaMapWrapper(mediaMap: list).toJson(),
          ttl: const Duration(minutes: 15),
        );
      } catch (_) {}
    } else if (cachedMap != null && cachedMap.values.any((items) => items.isNotEmpty)) {
      return cachedMap;
    }

    return list;
  }

  Future<List<Media>> _filterRecentUpdates(Page? page) async {
    List<Media>? process(Map<String, dynamic> params) {
      var listOnly = params['listOnly'] as bool;
      var adultOnly = params['adultOnly'] as bool;
      final idArr = <int>{};
      var airingSchedules = params['list'] as List<api.AiringSchedule>?;
      return airingSchedules
          ?.where((i) {
            final media = i.media;
            if (media == null || idArr.contains(media.id)) return false;

            final shouldAdd =
                (!listOnly && adultOnly && media.isAdult == true) ||
                    (!listOnly && !adultOnly && media.isAdult == false) ||
                    (listOnly && media.mediaListEntry != null);

            if (shouldAdd) {
              idArr.add(media.id);
              return true;
            }
            return false;
          })
          .map((i) => Media.mediaData(i.media!))
          .toList();
    }

    if (page == null || page.airingSchedules == null) return [];
    var list = await compute(process, {
      'listOnly': loadData(PrefName.recentlyListOnly),
      'adultOnly': loadData(PrefName.adultOnly),
      'list': page.airingSchedules
    });
    return list ?? [];
  }

  Future<List<Media>> _getRecentUpdates(int page) async {
    final useUserToken = Anilist.token.value.isNotEmpty && (loadData(PrefName.includeAnimeList) == true);
    final res = await executeQuery<AnimeListResponse>(
      '{recentUpdates: ${_recentAnimeUpdates(page)}}',
      force: true,
      useToken: useUserToken,
    );
    return await _filterRecentUpdates(res?.data?.recentUpdates);
  }
}

String _queryAnimeList() {
  final animeLayoutMap = loadData(PrefName.anilistAnimeLayout);
  var currentSeasonMap = Anilist.currentSeasons[1];
  var season = currentSeasonMap.keys.first;
  var year = currentSeasonMap.values.first;
  final extra = [
    'popularAnime: ${_buildQueryString("POPULARITY_DESC", "ANIME")}',
    'trendingAnime: ${_buildQueryString("TRENDING_DESC", "ANIME", perPage: 12, season: season, seasonYear: year, applyIncludeListFilter: false)}',
  ];
  final Map<String, List<String>> queryMappings = {
    'Recent Updates': [
      'recentUpdates: ${_recentAnimeUpdates(1)}',
    ],
    'Trending Movies': [
      'trendingMovies: ${_buildQueryString("POPULARITY_DESC", "ANIME", format: "MOVIE")}'
    ],
    'Top Rated Series': [
      'topRatedSeries: ${_buildQueryString("SCORE_DESC", "ANIME", format: 'TV')}'
    ],
    'Most Favourite Series': [
      'mostFavSeries: ${_buildQueryString("FAVOURITES_DESC", "ANIME", format: 'TV')}'
    ],
  };
  final orderedQueries = animeLayoutMap.entries
      .where((entry) => entry.value && queryMappings.containsKey(entry.key))
      .expand((entry) => queryMappings[entry.key]!)
      .toList();
  final allQueries = [...orderedQueries, ...extra].join(",");
  return "{$allQueries}";
}

String _queryMangaList() {
  final mangaLayoutMap = loadData(PrefName.anilistMangaLayout);
  final extra = [
    'trending: ${_buildQueryString("TRENDING_DESC", "MANGA", format: "MANGA", perPage: 12, country: "JP", applyIncludeListFilter: false)}',
    'popularManga: ${_buildQueryString("POPULARITY_DESC", "MANGA", perPage: 50, country: "JP")}',
  ];
  final Map<String, List<String>> queryMappings = {
    'Trending Manhwa': [
      'trendingManhwa: ${_buildQueryString("POPULARITY_DESC", "MANGA", country: "KR")}'
    ],
    'Trending Novels': [
      'trendingNovel: ${_buildQueryString("POPULARITY_DESC", "MANGA", format: "NOVEL", country: "JP")}'
    ],
    'Top Rated Manga': [
      'topRated: ${_buildQueryString("SCORE_DESC", "MANGA")}'
    ],
    'Most Favourite Manga': [
      'mostFav: ${_buildQueryString("FAVOURITES_DESC", "MANGA")}'
    ],
  };
  final orderedQueries = mangaLayoutMap.entries
      .where((entry) => entry.value && queryMappings.containsKey(entry.key))
      .expand((entry) => queryMappings[entry.key]!)
      .toList();
  final allQueries = [...orderedQueries, ...extra].join(",");
  return "{$allQueries}";
}

Future<List<Media>> _mediaList(Page? media) async {
  if (media == null || media.media == null) {
    return [];
  }
  return await compute(_processMediaPage, media.media!);
}

List<Media> _processMediaPage(List<api.Media> mediaItems) {
  return mediaItems.map((media) => Media.mediaData(media)).toList();
}

String _buildQueryString(String sort, String type,
    {String? format,
    String? country,
    String? season,
    int? seasonYear,
    int perPage = 50,
    bool applyIncludeListFilter = true}) {
  final includeList = !applyIncludeListFilter
      ? ""
      : (type == "ANIME" && !loadData(PrefName.includeAnimeList))
          ? "onList:false"
          : (type == "MANGA" && !loadData(PrefName.includeMangaList))
              ? "onList:false"
              : "";

  final isAdult = loadData(PrefName.adultOnly) ? "isAdult:true" : "";

  final formatFilter = format != null ? "format:$format, " : "";

  final countryFilter = country != null ? "countryOfOrigin:$country, " : "";
  final seasonFilter = season != null ? "season:$season, " : "";
  final seasonYearFilter = seasonYear != null ? "seasonYear:$seasonYear, " : "";

  return """Page(page:1,perPage:$perPage){
    pageInfo{
      hasNextPage 
      total
    }
    media(
      sort:$sort, 
      type:$type, 
      $formatFilter 
      $countryFilter 
      $seasonFilter 
      $seasonYearFilter 
      $includeList 
      $isAdult
    ){
      id 
      idMal 
      status 
      chapters 
      episodes 
      nextAiringEpisode{
        episode
        airingAt
        timeUntilAiring
      } 
      isAdult 
      type 
      meanScore 
      isFavourite 
      format 
      genres
      bannerImage 
      countryOfOrigin 
      coverImage{
        large
      } 
      title{
        english 
        romaji 
        userPreferred
      } 
      mediaListEntry{
        id
        progress 
        private 
        score(format:POINT_100) 
        status
        notes
        repeat
        startedAt {
          year
          month
          day
        }
        completedAt {
          year
          month
          day
        }
      }
    }
  }""";
}

String _recentAnimeUpdates(int page) {
  final currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final timeLimit = currentTime - 10000;

  return """Page(page:$page,perPage:50){
    pageInfo{
      hasNextPage
      total
    }
    airingSchedules(
      airingAt_greater:0, 
      airingAt_lesser:$timeLimit, 
      sort:TIME_DESC
    ){
      episode 
      airingAt 
      media{
        id 
        idMal 
        status 
        chapters 
        episodes 
        nextAiringEpisode{episode} 
        isAdult 
        type 
        meanScore 
        isFavourite 
        format 
        bannerImage 
        countryOfOrigin 
        coverImage{large} 
        title{
          english 
          romaji 
          userPreferred
        } 
        mediaListEntry{
          id
          progress 
          private 
          score(format:POINT_100) 
          status
          notes
          repeat
          startedAt {
            year
            month
            day
          }
          completedAt {
            year
            month
            day
          }
        }
      }
    }
  }""";
}
