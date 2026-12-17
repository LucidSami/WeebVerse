import '../../../../Models/Source.dart';

class CdSource extends Source {
  String? internalName;
  String? pluginUrl;

  CdSource({
    super.id,
    super.name,
    super.baseUrl,
    super.lang,
    super.isNsfw,
    super.iconUrl,
    super.version,
    super.versionLast,
    super.itemType,
    super.repo,
    super.hasUpdate,
    super.supportsLatest,
    super.supportsPopular,
    super.tvTypes,
    super.sourcePlugin,
    super.managerId = 'cloudstream_desktop',
    this.internalName,
    this.pluginUrl,
  });

  factory CdSource.fromJson(Map<String, dynamic> json) {
    final parsedBase = Source.fromJson(json);
    return CdSource(
      id:
          json['id']?.toString().toLowerCase() ??
          json['name']?.toString().toLowerCase() ??
          '',
      name: json['name'],
      baseUrl: json['baseUrl'],
      lang: json['language'] ?? json['lang'],
      iconUrl: json['iconUrl'],
      isNsfw: json['isNsfw'] ?? false,
      version: json['version']?.toString() ?? "1.0.0",
      versionLast: json['versionLast'] ?? "1.0.0",
      repo: json['repo'],
      hasUpdate: json['hasUpdate'] ?? false,
      itemType: json['itemType'] != null ? parsedBase.itemType : ItemType.anime,
      supportsLatest: json['supportsLatest'] ?? json['hasMainPage'] ?? false,
      supportsPopular: json['supportsPopular'] ?? json['hasMainPage'] ?? false,
      tvTypes: parsedBase.tvTypes,
      sourcePlugin: parsedBase.sourcePlugin,
      managerId: json['managerId']?.toString() ?? 'cloudstream_desktop',
      internalName: json['internalName'] ?? json['name'],
      pluginUrl: json['pluginUrl'] ?? json['plugin'] ?? json['url'],
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final map = super.toJson();
    map['internalName'] = internalName;
    map['plugin'] = pluginUrl;
    if (pluginUrl != null) map['pluginUrl'] = pluginUrl;
    return map;
  }
}
