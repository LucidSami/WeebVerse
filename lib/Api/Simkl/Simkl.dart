import 'package:flutter/cupertino.dart';
import 'package:get/get.dart';

import '../../Preferences/PrefManager.dart';
import '../../Services/ApiCacheManager.dart';
import '../../Services/BaseServiceData.dart';
import '../../Widgets/CustomBottomDialog.dart';
import 'Login.dart' as simkl_login;
import 'SimklMutations.dart';
import 'SimklQueries.dart';
import 'SimklSyncManager.dart';

var Simkl = Get.put(SimklController());

class SimklController extends BaseServiceData {
  static SimklController get instance =>
      Get.isRegistered<SimklController>() ? Get.find<SimklController>() : Simkl;

  final RxInt moviesWatched = 0.obs;

  SimklController() {
    query = SimklQueries();
    mutations = SimklMutations();
  }

  @override
  bool getSavedToken() {
    final savedToken = loadData(PrefName.simklToken);
    if (savedToken.isEmpty) {
      token.value = '';
      isInitialized.value = false;
      return false;
    }
    token.value = savedToken;

    final cachedUser = loadData(PrefName.simklUsername);
    if (cachedUser.isNotEmpty) {
      username.value = cachedUser;
    }
    final cachedAvatar = loadData(PrefName.simklAvatar);
    if (cachedAvatar.isNotEmpty) {
      avatar.value = cachedAvatar;
    }
    final cachedBg = loadData(PrefName.simklBanner);
    if (cachedBg.isNotEmpty) {
      bg.value = cachedBg;
    }
    final cachedId = loadData(PrefName.simklUserId);
    if (cachedId > 0) {
      userid = cachedId;
    }
    final cachedMovies = loadData(PrefName.simklMoviesWatched);
    moviesWatched.value = cachedMovies >= 0 ? cachedMovies : 0;
    chapterRead = moviesWatched.value;
    final cachedEps = loadData(PrefName.simklEpisodesWatched);
    episodesWatched = cachedEps >= 0 ? cachedEps : 0;

    isInitialized.value = cachedUser.isNotEmpty;
    if (!isInitialized.value) {
      query?.getUserData();
    }
    return token.isNotEmpty;
  }

  @override
  Future<void> saveToken(String newToken) async {
    final cleaned = newToken.trim();
    if (cleaned.isEmpty) return;
    token.value = cleaned;
    saveData(PrefName.simklToken, cleaned);
    final ok = await (query?.getUserData(force: true) ?? Future.value(false));
    isInitialized.value = ok;
    if (!ok) {
      token.value = '';
      saveData(PrefName.simklToken, '');
      throw Exception('Failed to verify Simkl token with Simkl API');
    }
  }

  @override
  void login(BuildContext context) {
    showCustomBottomDialog(context, simkl_login.login(context));
  }

  @override
  void removeSavedToken() {
    token.value = '';
    username.value = '';
    avatar.value = '';
    bg.value = '';
    userid = null;
    episodesWatched = null;
    chapterRead = null;
    moviesWatched.value = 0;
    isInitialized.value = false;

    saveData(PrefName.simklToken, '');
    saveData(PrefName.simklUsername, '');
    saveData(PrefName.simklAvatar, '');
    saveData(PrefName.simklBanner, '');
    saveData(PrefName.simklUserId, -1);
    saveData(PrefName.simklMoviesWatched, 0);
    saveData(PrefName.simklEpisodesWatched, 0);
    ApiCacheManager.instance.invalidatePrefix('simkl_');
    SimklSyncManager.instance.clear();
  }
}
