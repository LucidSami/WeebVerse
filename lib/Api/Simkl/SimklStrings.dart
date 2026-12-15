import '../../Preferences/PrefManager.dart';

class SimklStrings {
  static const String apiBase = 'https://api.simkl.com';
  static const String webBase = 'https://simkl.com';
  static const String imageBase = 'https://simkl.in';
  static const String redirectUri = 'weebverse://simkl';

  static const String defaultClientId =
      '8619718cebfec7ce9a405b856bbd4a7508ec29168072402dfd8ca3a65c56df3f';

  static String get customClientId {
    try {
      return loadData(PrefName.simklCustomClientId).trim();
    } catch (_) {
      return '';
    }
  }

  static String get customClientSecret {
    try {
      return loadData(PrefName.simklCustomClientSecret).trim();
    } catch (_) {
      return '';
    }
  }

  static String get clientId {
    final custom = customClientId;
    if (custom.isNotEmpty) return custom;
    const envId = String.fromEnvironment('SIMKL_CLIENT_ID');
    return envId.isNotEmpty ? envId : defaultClientId;
  }

  static String get clientSecret {
    final custom = customClientSecret;
    if (custom.isNotEmpty) return custom;
    return const String.fromEnvironment('SIMKL_CLIENT_SECRET');
  }

  static bool get hasWeebVerseApp => clientId != defaultClientId;
  static bool get supportsBrowserOAuth => clientSecret.isNotEmpty;

  static String? posterUrl(String? poster) {
    final p = poster?.trim();
    if (p == null || p.isEmpty || p == 'null') return null;
    if (p.startsWith('http://') || p.startsWith('https://')) return p;
    return '$imageBase/posters/${p}_m.webp';
  }

  static String? fanartUrl(String? fanart) {
    final f = fanart?.trim();
    if (f == null || f.isEmpty || f == 'null') return null;
    if (f.startsWith('http://') || f.startsWith('https://')) return f;
    return '$imageBase/fanart/${f}_mobile.jpg';
  }

  static String? episodeThumbUrl(String? img) {
    final e = img?.trim();
    if (e == null || e.isEmpty || e == 'null') return null;
    if (e.startsWith('http://') || e.startsWith('https://')) return e;
    return '$imageBase/episodes/${e}_c.webp';
  }

  static String toSimklStatus(String? internalStatus) {
    switch (internalStatus?.toUpperCase()) {
      case 'CURRENT':
      case 'WATCHING':
      case 'REPEATING':
        return 'watching';
      case 'COMPLETED':
        return 'completed';
      case 'PAUSED':
      case 'ON HOLD':
      case 'HOLD':
        return 'hold';
      case 'DROPPED':
        return 'dropped';
      case 'PLANNING':
      case 'PLAN TO WATCH':
      case 'PLANTOWATCH':
      default:
        return 'plantowatch';
    }
  }

  static String fromSimklStatus(String? simklStatus) {
    switch (simklStatus?.toLowerCase().trim()) {
      case 'watching':
        return 'CURRENT';
      case 'completed':
        return 'COMPLETED';
      case 'hold':
      case 'on_hold':
        return 'PAUSED';
      case 'dropped':
        return 'DROPPED';
      case 'plantowatch':
      case 'plan_to_watch':
      case 'planning':
        return 'PLANNING';
      default:
        return 'PLANNING';
    }
  }

  static String displayStatus(String? internalStatus) {
    switch (internalStatus?.toUpperCase()) {
      case 'CURRENT':
        return 'Watching';
      case 'COMPLETED':
        return 'Completed';
      case 'PAUSED':
        return 'On Hold';
      case 'DROPPED':
        return 'Dropped';
      case 'PLANNING':
      default:
        return 'Plan to Watch';
    }
  }

  static const List<String> genres = [
    'Action',
    'Adventure',
    'Animation',
    'Biography',
    'Comedy',
    'Crime',
    'Documentary',
    'Drama',
    'Family',
    'Fantasy',
    'History',
    'Horror',
    'Music',
    'Mystery',
    'Romance',
    'Sci-Fi',
    'Sport',
    'Suspense',
    'Thriller',
    'War',
    'Western',
  ];

  static const Map<String, String> sortOptions = {
    'Popular': 'popular',
    'Trending': 'trending',
    'Top Rated': 'rank',
    'Newest': 'release-date',
  };
}
