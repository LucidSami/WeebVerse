part of '../AnilistMutations.dart';

Map<String, dynamic>? _fuzzyDateToMap(FuzzyDate? date) {
  if (date == null || date.year == null) return null;
  return {
    'year': date.year,
    if (date.month != null) 'month': date.month,
    if (date.day != null) 'day': date.day,
  };
}

@visibleForTesting
Map<String, dynamic> buildEditListVariables(
  Media media, {
  List<String>? customList,
  bool includePrivate = true,
}) {
  final startMap = _fuzzyDateToMap(media.userStartedAt);
  final completedMap = _fuzzyDateToMap(media.userCompletedAt);
  return <String, dynamic>{
    'mediaID': media.id,
    if (includePrivate) 'private': media.isListPrivate,
    if (media.userProgress != null) 'progress': media.userProgress,
    if (media.userScore != null) 'scoreRaw': media.userScore,
    if (media.userRepeat > 0) 'repeat': media.userRepeat,
    if (media.notes != null) 'notes': media.notes,
    if (media.userStatus != null && media.userStatus!.isNotEmpty)
      'status': media.userStatus,
    'start': ?startMap,
    'completed': ?completedMap,
    'customLists': ?customList,
  };
}

extension on AnilistMutations {
  Future<bool> _editList(
    Media media, {
    List<String>? customList,
    bool includePrivate = true,
    bool showError = true,
  }) async {
    if (Anilist.token.value.isEmpty || Anilist.userid == null) {
      return false;
    }

    const query = '''
      mutation (
        \$mediaID: Int,
        \$progress: Int,
        \$private: Boolean,
        \$repeat: Int,
        \$notes: String,
        \$customLists: [String],
        \$scoreRaw: Int,
        \$status: MediaListStatus,
        \$start: FuzzyDateInput,
        \$completed: FuzzyDateInput
      ) {
        SaveMediaListEntry(
          mediaId: \$mediaID,
          progress: \$progress,
          repeat: \$repeat,
          notes: \$notes,
          private: \$private,
          scoreRaw: \$scoreRaw,
          status: \$status,
          startedAt: \$start,
          completedAt: \$completed,
          customLists: \$customLists
        ) {
          id
          score(format: POINT_10_DECIMAL)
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
    ''';

    final variables = jsonEncode(
      buildEditListVariables(
        media,
        customList: customList,
        includePrivate: includePrivate,
      ),
    );
    final res = await executeQuery<Map<String, dynamic>>(
      query.trim(),
      variables: variables,
      show: showError,
    );
    final entry = res?['data']?['SaveMediaListEntry'];
    if (entry is Map) {
      media.userListId = (entry['id'] as int?) ?? media.userListId;
      return true;
    }
    if (showError) {
      snackString('Failed to save to AniList');
    }
    return false;
  }
}
