import 'package:collection/collection.dart';
import 'package:weebverse/Services/Screens/BaseLoginScreen.dart';
import 'package:flutter/material.dart';

import '../Api/Anilist/AnilistService.dart';
import '../Api/MyAnimeList/MalService.dart';
import '../Api/Simkl/SimklService.dart';
import '../DataClass/Media.dart';
import '../Screens/HomeNavBar.dart';
import '../Theme/LanguageSwitcher.dart';
import 'BaseServiceData.dart';
import 'Screens/BaseAnimeScreen.dart';
import 'Screens/BaseHomeScreen.dart';
import 'Screens/BaseMangaScreen.dart';
import 'Screens/BaseSearchScreen.dart';

abstract class MediaService {
  static final List<MediaService> _instances = [];

  MediaService() {
    _instances.add(this);
  }

  String get getName;

  List<NavItem> get navBarItem => [
        NavItem(
            index: 0,
            icon: Icons.movie_filter_rounded,
            label: getString.anime.toUpperCase()),
        NavItem(
            index: 1,
            icon: Icons.home_rounded,
            label: getString.home.toUpperCase()),
        NavItem(
            index: 2,
            icon: Icons.import_contacts,
            label: getString.manga.toUpperCase()),
      ];

  static List<MediaService> get allServices => List.unmodifiable(_instances);

  static MediaService serviceForMedia(Media media, [MediaService? fallback]) {
    if (media.simkl) {
      final simkl = _instances.firstWhereOrNull((s) => s is SimklService);
      if (simkl != null) return simkl;
    } else if (media.mal) {
      final mal = _instances.firstWhereOrNull((s) => s is MalService);
      if (mal != null) return mal;
    } else {
      final anilist = _instances.firstWhereOrNull((s) => s is AnilistService);
      if (anilist != null) return anilist;
    }
    return fallback ?? _instances.first;
  }

  String get iconPath;

  BaseServiceData get data;

  BaseHomeScreen? homeScreen;

  BaseAnimeScreen? animeScreen;

  BaseMangaScreen? mangaScreen;

  BaseLoginScreen? loginScreen;

  BaseSearchScreen? searchScreen;

  void listEditor(BuildContext context, Media media) => {};

  void compactListEditor(BuildContext context, Media media) => {};

  Widget notImplemented(String name) {
    return Center(
      child: Text(
        "$name not implemented on $getName",
      ),
    );
  }

  static void init() {
    AnilistService();
    MalService();
    SimklService();
  }
}
