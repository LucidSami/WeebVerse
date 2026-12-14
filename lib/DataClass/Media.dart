import 'dart:math';

import 'package:weebverse/Preferences/IsarDataClasses/MediaSettings/MediaSettings.dart';
import 'package:weebverse_extension_bridge/weebverse_extension_bridge.dart';
import 'package:json_annotation/json_annotation.dart';

import '../Api/Anilist/Data/fuzzyData.dart';
import '../Api/Anilist/Data/media.dart' as anilistApi;
import '../Api/Anilist/Data/others.dart';
import '../Api/MyAnimeList/Data/media.dart' as malApi;
import '../Preferences/PrefManager.dart';
import 'Anime.dart';
import 'Author.dart';
import 'Character.dart';
import 'Manga.dart';
import 'User.dart';

part 'Data/Media.g.dart';
part 'Media/AnilistMedia.dart';
part 'Media/MalMedia.dart';

class MediaMapWrapper {
  final Map<String, List<Media>> mediaMap;

  MediaMapWrapper({required this.mediaMap});

  factory MediaMapWrapper.fromJson(Map<String, dynamic> json) {
    return MediaMapWrapper(
      mediaMap: json.map(
        (key, value) => MapEntry(
          key,
          (value as List).map((e) => Media.fromJson(e)).toList(),
        ),
      ),
    );
  }

  Map<String, dynamic> toJson() {
    return mediaMap.map(
      (key, value) =>
          MapEntry(key, value.map((media) => media.toJson()).toList()),
    );
  }
}

@JsonSerializable()
class Media {
  final Anime? anime;
  final Manga? manga;
  int id;

  String? typeMAL;
  final String? name;
  final String nameRomaji;
  final String userPreferredName;
  String? nameNative;

  String? cover;
  String? banner;
  String? relation;
  int? favourites;
  bool? minimal = false;
  bool isAdult;
  bool isFav = false;
  bool notify = false;

  int? userListId;
  bool isListPrivate = false;
  String? notes;
  int? userProgress;
  String? userStatus;
  int? userScore = 0;
  int userRepeat = 0;
  int? userUpdatedAt;
  FuzzyDate? userStartedAt = FuzzyDate();
  FuzzyDate? userCompletedAt = FuzzyDate();
  Map<String, bool>? inCustomListsOf;
  int? userFavOrder;

  String? status;
  String? format;
  String? source;
  String? countryOfOrigin;
  final int? meanScore;
  List<String> genres = [];
  List<String> tags = [];
  List<String> spoilerTags = [];
  List<anilistApi.MediaRanking>? rankings;
  List<anilistApi.MediaExternalLink>? externalLinks;
  anilistApi.MediaStats? stats;
  String? description;
  List<String> synonyms = [];
  String? trailer;
  FuzzyDate? startDate;
  FuzzyDate? endDate;
  int? popularity;

  int? timeUntilAiring;

  List<character>? characters;
  List<Review>? review;
  List<author>? staff;
  Media? prequel;
  Media? sequel;
  List<Media>? relations;
  List<Media>? recommendations;
  List<userData>? users;
  String? vrvId;
  String? crunchySlug;

  String? nameMAL;
  String? shareLink;
  MediaSettings settings = MediaSettings();
  List<anilistApi.MediaStreamingEpisode>? streamingEpisodes;

  bool cameFromContinue = false;
  bool cameFromHome = false;
  bool mal = false;
  bool simkl = false;
  String? simklType;
  String? idImdb;
  int? idTmdb;
  double? imdbScore;
  int? imdbVotes;
  double? simklScore;
  int? simklVotes;
  int? totalSeasons;
  int? userSeason;
  String? certification;
  String? network;
  String? director;
  int? runtimeMinutes;
  List<String>? simklWatchedEpisodes;
  bool kitsu = false;
  int? idAnilist;
  int? idMAL;
  double? malScore;
  int? airingAtTimestamp;
  String? idKitsu;
  Source? sourceData;

  Media({
    this.anime,
    this.manga,
    required this.id,
    this.typeMAL,
    this.name,
    required this.nameRomaji,
    required this.userPreferredName,
    this.nameNative,
    this.cover,
    this.banner,
    this.relation,
    this.favourites,
    this.minimal = false,
    this.isAdult = false,
    this.isFav = false,
    this.notify = false,
    this.userListId,
    this.isListPrivate = false,
    this.notes,
    this.userProgress,
    this.userStatus,
    this.userScore = 0,
    this.userRepeat = 0,
    this.userUpdatedAt,
    this.userStartedAt,
    this.userCompletedAt,
    this.inCustomListsOf,
    this.userFavOrder,
    this.status,
    this.format,
    this.source,
    this.countryOfOrigin,
    this.meanScore,
    this.genres = const [],
    this.tags = const [],
    this.spoilerTags = const [],
    this.rankings,
    this.externalLinks,
    this.stats,
    this.description,
    this.synonyms = const [],
    this.trailer,
    this.startDate,
    this.endDate,
    this.popularity,
    this.timeUntilAiring,
    this.characters,
    this.review,
    this.staff,
    this.prequel,
    this.sequel,
    this.relations,
    this.recommendations,
    this.users,
    this.vrvId,
    MediaSettings? settings,
    this.crunchySlug,
    this.nameMAL,
    this.shareLink,
    this.streamingEpisodes,
    this.idKitsu,
    this.idAnilist,
    this.idMAL,
    this.malScore,
    this.airingAtTimestamp,
    this.cameFromContinue = false,
    this.cameFromHome = false,
    this.mal = false,
    this.simkl = false,
    this.simklType,
    this.idImdb,
    this.idTmdb,
    this.imdbScore,
    this.imdbVotes,
    this.simklScore,
    this.simklVotes,
    this.totalSeasons,
    this.userSeason,
    this.certification,
    this.network,
    this.director,
    this.runtimeMinutes,
    this.simklWatchedEpisodes,
    this.kitsu = false,
    this.sourceData,
  }) : settings = settings ?? MediaSettings();

  bool get isSimklMovie =>
      simkl && (simklType == 'movies' || format?.toUpperCase() == 'MOVIE');

  bool get isSimklShow => simkl && !isSimklMovie;

  bool isEpisodeWatched(DEpisode ep) {
    if (!simkl) {
      if (userProgress == null || userProgress! <= 0) return false;
      final epNum = double.tryParse(ep.episodeNumber.trim());
      if (epNum == null) return false;
      return userProgress!.toDouble() >= epNum;
    }
    if (isSimklMovie) {
      return userStatus == 'COMPLETED' || (userProgress ?? 0) >= 1;
    }
    final epInt = int.tryParse(ep.episodeNumber.trim()) ??
        double.tryParse(ep.episodeNumber.trim())?.toInt();
    final seasonInt = int.tryParse((ep.season ?? '').trim()) ?? 1;
    if (epInt != null &&
        simklWatchedEpisodes != null &&
        simklWatchedEpisodes!.isNotEmpty) {
      final token = 'S${seasonInt}E$epInt';
      if (simklWatchedEpisodes!.contains(token)) return true;
    }
    if (epInt == null) return false;
    if (userSeason != null && userSeason! > 0) {
      if (seasonInt < userSeason!) return true;
      if (seasonInt > userSeason!) return false;
    } else if (seasonInt > 1) {
      return false;
    }
    return userProgress != null && userProgress! >= epInt;
  }

  String episodeProgressKey(DEpisode ep) {
    if (!simkl) return ep.episodeNumber;
    if (isSimklMovie) return 'movie';
    final rawSeason = (ep.season ?? '').trim();
    if (rawSeason.isNotEmpty) {
      return 'S${rawSeason}E${ep.episodeNumber}';
    }
    return ep.episodeNumber;
  }

  factory Media.fromJson(Map<String, dynamic> json) {
    final rawName = json['name'] as String?;
    final rawUserPref = json['userPreferredName'] as String?;
    final rawRomaji = json['nameRomaji'] as String?;
    final isMal = json['mal'] as bool? ?? false;
    final isSimkl = json['simkl'] as bool? ?? false;

    // For AniList media, ensure English title is prioritized over romaji
    if (!isMal && !isSimkl && rawName != null && rawName.trim().isNotEmpty) {
      if (rawUserPref == null || rawUserPref.isEmpty || rawUserPref == rawRomaji) {
        final mutableJson = Map<String, dynamic>.from(json);
        mutableJson['userPreferredName'] = rawName.trim();
        return _$MediaFromJson(mutableJson);
      }
    }
    return _$MediaFromJson(json);
  }

  Map<String, dynamic> toJson() => _$MediaToJson(this);

  String mainName() => (name != null && name!.trim().isNotEmpty)
      ? name!.trim()
      : ((userPreferredName.trim().isNotEmpty) ? userPreferredName.trim() : nameRomaji);

  //Anilist
  factory Media.mediaData(anilistApi.Media apiMedia) => _mediaData(apiMedia);

  factory Media.mediaEdgeData(anilistApi.MediaEdge apiMediaEdge) =>
      _mediaEdgeData(apiMediaEdge);

  factory Media.mediaListData(anilistApi.MediaList mediaList) =>
      _mediaListData(mediaList);

  //MyAnimeList
  factory Media.fromMal(malApi.Media apiMedia) => _fromMal(apiMedia);

  factory Media.skeleton() {
    final random = Random();
    final values = {'userScore': 26, 'meanScore': 32, 'userProgress': 100};

    final keys = values.keys.toList()..shuffle(random);
    final keepCount = random.nextInt(values.length + 1);

    final keptKeys = keys.take(keepCount).toSet();

    return Media(
      id: 0,
      nameRomaji: '',
      userPreferredName: 'dsfgdgf',
      genres: ["ergsdf", "fsdf", "ergsdf", "fsdf"],
      status: "who knows",
      isAdult: false,
      userScore: keptKeys.contains('userScore')
          ? values['userScore'] as int
          : 0,
      meanScore: keptKeys.contains('meanScore')
          ? values['meanScore'] as int
          : null,
      userProgress: keptKeys.contains('userProgress')
          ? values['userProgress'] as int
          : null,
    );
  }

  DMedia toDMedia() {
    return DMedia(
      title: name,
      url: shareLink,
      cover: cover,
      description: description,
    );
  }
}

extension M on Pages {
  List<Media> toMedia({bool isAnime = false, Source? source}) {
    return list.map((e) {
      var id = loadCustomData<int>('${source?.name}-${e.url}');
      if (id == null) {
        var hash = e.hashCode;
        saveCustomData('${source?.name}-${e.url}', hash);
        id = hash;
      }
      var coverUrl = e.cover?.trim();
      final baseUrl = source?.baseUrl;
      if (coverUrl != null && coverUrl.isNotEmpty) {
        if (coverUrl.startsWith('//')) {
          coverUrl = 'https:$coverUrl';
        } else if (coverUrl.startsWith('/') &&
            baseUrl != null &&
            baseUrl.isNotEmpty) {
          final base = baseUrl.endsWith('/')
              ? baseUrl.substring(0, baseUrl.length - 1)
              : baseUrl;
          coverUrl = '$base$coverUrl';
        }
      }
  return Media(
        id: id,
        name: e.title,
        cover: coverUrl,
        nameRomaji: e.title ?? '',
        userPreferredName: e.title ?? '',
        isAdult: false,
        shareLink: e.url,
        minimal: true,
        format: source?.itemType == ItemType.novel ? 'NOVEL' : null,
        anime: isAnime ? Anime() : null,
        manga: isAnime ? null : Manga(),
        sourceData: source,
        relation: source?.name ?? '',
      );
    }).toList();
  }
}

bool isNovelMedia(Media media, [Source? source]) {
  if (source?.itemType == ItemType.novel) return true;
  final fmt = media.format?.toLowerCase();
  if (fmt != null && fmt.contains('novel')) return true;
  return false;
}
