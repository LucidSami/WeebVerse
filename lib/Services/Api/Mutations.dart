import 'package:weebverse/DataClass/Media.dart';

abstract class Mutations {
  /// Edit user list. Returns true if the remote update succeeded.
  Future<bool> editList(
    Media media, {
    List<String>? customList,
    bool triggerRefresh = true,
  });

  /// Delete media from user list. Returns true if the remote deletion succeeded.
  Future<bool> deleteFromList(
    Media media, {
    bool triggerRefresh = true,
  });

  /// Set progress for a media episode or chapter. Returns true if the remote update succeeded.
  Future<bool> setProgress(
    Media media,
    String episodeNumber, {
    bool triggerRefresh = true,
  });

  /// Toggle favourite status for a media item on the active tracker.
  Future<bool> toggleFavourite(Media media) async => false;
}
