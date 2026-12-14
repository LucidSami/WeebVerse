class Source {
  String? id;
  String? name;
  String? baseUrl;
  String? lang;
  bool? isNsfw;
  String? iconUrl;
  String? version;
  String? versionLast;
  ItemType? itemType;
  String? repo;
  bool? hasUpdate;
  String? managerId;
  bool? supportsLatest;
  bool? supportsPopular;
  List<String>? tvTypes;
  String? sourcePlugin;

  Source({
    this.id = '',
    this.name = '',
    this.baseUrl = '',
    this.lang = '',
    this.iconUrl = '',
    this.isNsfw = false,
    this.version = "0.0.1",
    this.versionLast = "0.0.1",
    this.itemType = ItemType.manga,
    this.repo,
    this.hasUpdate = false,
    this.managerId,
    this.supportsLatest = false,
    this.supportsPopular = false,
    this.tvTypes,
    this.sourcePlugin,
  });

  static ItemType _parseItemType(Map<String, dynamic> json) {
    final raw = json['itemType'];
    if (raw is int && raw >= 0 && raw < ItemType.values.length) {
      return ItemType.values[raw];
    }
    if (raw is String) {
      final lower = raw.toLowerCase();
      for (final val in ItemType.values) {
        if (val.name.toLowerCase() == lower) return val;
      }
      final idx = int.tryParse(raw);
      if (idx != null && idx >= 0 && idx < ItemType.values.length) {
        return ItemType.values[idx];
      }
    }
    if (json['isManga'] == false) return ItemType.anime;
    return ItemType.manga;
  }

  Source.fromJson(Map<String, dynamic> json) {
    baseUrl = json['baseUrl'];
    iconUrl = json['iconUrl'];
    id = json['id']?.toString();
    itemType = _parseItemType(json);
    isNsfw = json['isNsfw'];
    lang = json['lang'];
    name = json['name'];
    version = json['version'];
    versionLast = json['versionLast'];
    repo = json['repo'];
    hasUpdate = json['hasUpdate'] ?? false;
    managerId = json['managerId'];
    supportsLatest = json['supportsLatest'] ?? false;
    supportsPopular = json['supportsPopular'] ?? false;
    tvTypes = (json['tvTypes'] as List?)
        ?.map((e) => e.toString().toUpperCase())
        .toList();
    sourcePlugin = (json['sourcePlugin'] ?? json['plugin'])?.toString();
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'lang': lang,
    'iconUrl': iconUrl,
    'isNsfw': isNsfw,
    'version': version,
    'versionLast': versionLast,
    'itemType': itemType?.index ?? 0,
    'repo': repo,
    'hasUpdate': hasUpdate,
    'managerId': managerId,
    'supportsLatest': supportsLatest,
    'supportsPopular': supportsPopular,
    if (tvTypes != null) 'tvTypes': tvTypes,
    if (sourcePlugin != null) 'sourcePlugin': sourcePlugin,
  };
}

enum ItemType {
  manga,
  anime,
  novel,
  movie;

  @override
  String toString() {
    switch (this) {
      case ItemType.manga:
        return 'Manga';
      case ItemType.anime:
        return 'Anime';
      case ItemType.novel:
        return 'Novel';
      case ItemType.movie:
        return 'Movies & TV';
    }
  }
}
