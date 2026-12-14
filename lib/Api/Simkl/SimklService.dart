import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../DataClass/Media.dart';
import '../../Screens/HomeNavBar.dart';
import '../../Services/BaseServiceData.dart';
import '../../Services/MediaService.dart';
import '../../Services/Screens/BaseAnimeScreen.dart';
import '../../Services/Screens/BaseHomeScreen.dart';
import '../../Services/Screens/BaseLoginScreen.dart';
import '../../Services/Screens/BaseMangaScreen.dart';
import '../../Services/Screens/BaseSearchScreen.dart';
import '../../Widgets/CustomBottomDialog.dart';
import 'Screen/SimklHomeScreen.dart';
import 'Screen/SimklMoviesScreen.dart';
import 'Screen/SimklSearchScreen.dart';
import 'Screen/SimklSeriesScreen.dart';
import 'Simkl.dart';
import 'SimklListEditor.dart';

class SimklService extends MediaService {
  SimklService() {
    Simkl.getSavedToken();
  }

  @override
  String get getName => 'Simkl';

  @override
  String get iconPath => 'assets/svg/simkl.svg';

  @override
  BaseServiceData get data => Simkl;

  @override
  List<NavItem> get navBarItem => [
        NavItem(
          index: 0,
          icon: Icons.local_movies_rounded,
          label: 'MOVIES',
        ),
        NavItem(
          index: 1,
          icon: Icons.home_rounded,
          label: 'HOME',
        ),
        NavItem(
          index: 2,
          icon: Icons.tv_rounded,
          label: 'SERIES',
        ),
      ];

  late final BaseAnimeScreen _animeScreen = Get.put(
    SimklMoviesScreen(Simkl),
    tag: 'SimklMoviesScreen',
    permanent: true,
  );

  @override
  BaseAnimeScreen get animeScreen => _animeScreen;

  late final BaseHomeScreen _homeScreen = Get.put(
    SimklHomeScreen(Simkl),
    tag: 'SimklHomeScreen',
    permanent: true,
  );

  @override
  BaseHomeScreen get homeScreen => _homeScreen;

  late final BaseMangaScreen _mangaScreen = Get.put(
    SimklSeriesScreen(Simkl),
    tag: 'SimklSeriesScreen',
    permanent: true,
  );

  @override
  BaseMangaScreen get mangaScreen => _mangaScreen;

  @override
  BaseLoginScreen get loginScreen => Get.put(
        SimklLoginScreen(Simkl),
        tag: 'SimklLoginScreen',
      );

  @override
  BaseSearchScreen get searchScreen => SimklSearchScreen(Simkl);

  @override
  void compactListEditor(BuildContext context, Media media) =>
      showCustomBottomDialog(
        context,
        SimklListEditorDialog(media: media, isCompact: true),
      );

  @override
  void listEditor(BuildContext context, Media media) => showCustomBottomDialog(
        context,
        SimklListEditorDialog(media: media, isCompact: false),
      );
}

class SimklLoginScreen extends BaseLoginScreen {
  final SimklController simkl;

  SimklLoginScreen(this.simkl);

  @override
  void login(BuildContext context) => simkl.login(context);
}
