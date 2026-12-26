import 'dart:convert';

import 'package:weebverse/DataClass/Media.dart';
import 'package:weebverse/Functions/Function.dart';
import 'package:weebverse/Functions/string_extensions.dart';
import 'package:weebverse/Services/Api/Mutations.dart';
import 'package:flutter/cupertino.dart';
import '../../Preferences/PrefManager.dart';
import '../../Services/ApiCacheManager.dart';

import 'Anilist.dart';
import 'Data/data.dart';
import 'Data/fuzzyData.dart';

part 'AnilistMutations/DeleteFromList.dart';

part 'AnilistMutations/SetProgress.dart';

part 'AnilistMutations/SetUserList.dart';

part 'AnilistMutations/ToggleFavourite.dart';

class AnilistMutations extends Mutations {
  final Future<T?> Function<T>(
    String query, {
    String variables,
    bool force,
    bool useToken,
    bool show,
  }) executeQuery;

  AnilistMutations(this.executeQuery);

  @override
  Future<bool> editList(
    Media media, {
    List<String>? customList,
    bool includePrivate = true,
    bool triggerRefresh = true,
  }) async {
    final ok = await _editList(
      media,
      customList: customList,
      includePrivate: includePrivate,
    );
    if (ok) {
      if (triggerRefresh) {
        ApiCacheManager.instance.invalidate('anilist_home_page');
        Refresh.trigger(RefreshId.Anilist.homePage);
        Refresh.trigger(media.id);
      }
    }
    return ok;
  }

  @override
  Future<bool> deleteFromList(
    Media media, {
    bool triggerRefresh = true,
  }) async {
    final ok = await _deleteFromList(media);
    if (ok) {
      if (triggerRefresh) {
        ApiCacheManager.instance.invalidate('anilist_home_page');
        Refresh.trigger(RefreshId.Anilist.homePage);
        Refresh.trigger(media.id);
      }
    }
    return ok;
  }

  @override
  Future<bool> setProgress(
    Media media,
    String episode, {
    bool triggerRefresh = true,
  }) async {
    final ok = await _setProgress(media, episode);
    if (ok) {
      if (triggerRefresh) {
        ApiCacheManager.instance.invalidate('anilist_home_page');
        Refresh.trigger(RefreshId.Anilist.homePage);
        Refresh.trigger(media.id);
      }
    }
    return ok;
  }

  @override
  Future<bool> toggleFavourite(Media media) async {
    return await _toggleFavourite(media);
  }
}
