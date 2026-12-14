part of '../AnilistMutations.dart';

extension on AnilistMutations {
  Future<bool> _deleteFromList(Media media) async {
    if (Anilist.token.value.isEmpty || Anilist.userid == null) {
      return false;
    }

    if (media.userListId == null) {
      var id = await getMediaListId(media);
      if (id == null) {
        debugPrint('MediaListId not found for media: ${media.name}');
        return true;
      }
      media.userListId = id;
    }

    const query = '''
        mutation(\$id: Int) {
            DeleteMediaListEntry(id: \$id) {
                deleted
            }
        }
    ''';
    final variables = jsonEncode({'id': media.userListId});
    final res = await executeQuery<Map<String, dynamic>>(
      query.trim(),
      variables: variables,
    );
    final deleted = res?['data']?['DeleteMediaListEntry']?['deleted'] == true;
    if (deleted) {
      media.userListId = null;
      snackString('Removed ${media.mainName()} from your list');
      return true;
    }
    snackString('Failed to remove from AniList');
    return false;
  }

  Future<int?> getMediaListId(Media media) async {
    var query = '''{Media(id:${media.id}){id,mediaListEntry{id}}}''';
    var res = await executeQuery<MediaResponse>(query, useToken: true);
    return res?.data?.media?.mediaListEntry?.id;
  }
}
