part of '../AnilistMutations.dart';

@visibleForTesting
Map<String, dynamic> buildProgressVariables({
  required int mediaId,
  required int progress,
  required String status,
  int? repeat,
  FuzzyDate? startedAt,
  FuzzyDate? completedAt,
}) {
  final startMap = _fuzzyDateToMap(startedAt);
  final completedMap = _fuzzyDateToMap(completedAt);
  return <String, dynamic>{
    'mediaID': mediaId,
    'progress': progress,
    'status': status,
    if (repeat != null && repeat > 0) 'repeat': repeat,
    'start': ?startMap,
    'completed': ?completedMap,
  };
}

extension on AnilistMutations {
  Future<bool> _setProgress(Media media, String episode) async {
    if (Anilist.token.value.isEmpty || Anilist.userid == null) {
      return false;
    }

    final progress = episode.toDouble().toInt();
    final totalEp = media.anime?.totalEpisodes;
    final totalCh = media.manga?.totalChapters;
    final isCompleted = (totalEp != null && totalEp > 0 && progress >= totalEp) ||
        (totalCh != null && totalCh > 0 && progress >= totalCh);

    final upperStatus = media.userStatus?.toUpperCase();
    final oldProgress = media.userProgress ?? 0;
    final isRewatch = upperStatus == 'REPEATING' ||
        upperStatus == 'REWATCHING' ||
        upperStatus == 'REREADING' ||
        (upperStatus == 'COMPLETED' && progress < oldProgress);

    final targetStatus = isCompleted
        ? 'COMPLETED'
        : (isRewatch ? 'REPEATING' : 'CURRENT');
    final newRepeat =
        (isCompleted && isRewatch) ? media.userRepeat + 1 : media.userRepeat;

    final startedAtToSend = (!isRewatch && media.userStartedAt?.year == null)
        ? _currentFuzzyDate()
        : media.userStartedAt;
    final completedAtToSend =
        (isCompleted && !isRewatch && media.userCompletedAt?.year == null)
            ? _currentFuzzyDate()
            : media.userCompletedAt;

    const query = '''
      mutation (
        \$mediaID: Int,
        \$progress: Int,
        \$status: MediaListStatus,
        \$repeat: Int,
        \$start: FuzzyDateInput,
        \$completed: FuzzyDateInput
      ) {
        SaveMediaListEntry(
          mediaId: \$mediaID,
          progress: \$progress,
          status: \$status,
          repeat: \$repeat,
          startedAt: \$start,
          completedAt: \$completed
        ) {
          id
          status
          progress
        }
      }
    ''';

    final variables = jsonEncode(
      buildProgressVariables(
        mediaId: media.id,
        progress: progress,
        status: targetStatus,
        repeat: newRepeat > 0 ? newRepeat : null,
        startedAt: startedAtToSend,
        completedAt: completedAtToSend,
      ),
    );

    final res = await executeQuery<Map<String, dynamic>>(
      query.trim(),
      variables: variables,
      show: true,
    );

    final entry = res?['data']?['SaveMediaListEntry'];
    if (entry is! Map) {
      debugPrint('AniList setProgress failed for mediaId=${media.id}');
      return false;
    }

    final rawServerStatus = entry['status']?.toString().trim();
    final serverStatus =
        (rawServerStatus != null && rawServerStatus.isNotEmpty)
            ? rawServerStatus.toUpperCase()
            : targetStatus;
    final serverProgress = (entry['progress'] as num?)?.toInt() ?? progress;

    media.userListId = (entry['id'] as int?) ?? media.userListId;
    media.userProgress = serverProgress;
    media.userStatus = serverStatus;
    media.userRepeat = newRepeat;
    media.userStartedAt = startedAtToSend;
    media.userCompletedAt = (serverStatus == 'COMPLETED' &&
            !isRewatch &&
            media.userCompletedAt?.year == null)
        ? (completedAtToSend ?? _currentFuzzyDate())
        : completedAtToSend;

    if (progress > oldProgress) {
      if (media.anime != null && Anilist.episodesWatched != null) {
        Anilist.episodesWatched =
            Anilist.episodesWatched! + (progress - oldProgress);
        saveData(PrefName.anilistEpisodesWatched, Anilist.episodesWatched!);
        Anilist.notifyStatsChanged();
      } else if (media.manga != null && Anilist.chapterRead != null) {
        Anilist.chapterRead = Anilist.chapterRead! + (progress - oldProgress);
        saveData(PrefName.anilistChaptersRead, Anilist.chapterRead!);
        Anilist.notifyStatsChanged();
      }
    }

    snackString("Setting progress to ${media.userProgress}");
    return true;
  }
}

FuzzyDate _currentFuzzyDate() {
  final currentDate = DateTime.now();
  return FuzzyDate(
    year: currentDate.year,
    month: currentDate.month,
    day: currentDate.day,
  );
}
