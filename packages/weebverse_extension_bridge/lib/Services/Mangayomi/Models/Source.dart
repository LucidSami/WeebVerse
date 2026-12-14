import '../../../Models/Source.dart';
import '../Eval/dart/model/m_source.dart' as m;
import '../Util/string_extensions.dart';

class MSource extends Source {
  String? sourceCode;

  String? sourceCodeUrl;

  String? headers;

  SourceCodeLanguage sourceCodeLanguage = SourceCodeLanguage.dart;

  MSource({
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
    super.managerId,
    super.supportsLatest,
    super.supportsPopular,
    this.sourceCodeUrl,
    this.sourceCode,
    this.headers,
    this.sourceCodeLanguage = SourceCodeLanguage.dart,
  });

  factory MSource.fromJson(Map<String, dynamic> json) {
    final base = Source.fromJson(json);
    final isLnReader = json['site'] != null && json['url'] != null && json['sourceCodeLanguage'] == null;

    SourceCodeLanguage parseLang(dynamic raw) {
      if (raw is int && raw >= 0 && raw < SourceCodeLanguage.values.length) {
        return SourceCodeLanguage.values[raw];
      }
      if (raw is String) {
        final lower = raw.toLowerCase();
        for (final val in SourceCodeLanguage.values) {
          if (val.name.toLowerCase() == lower) return val;
        }
        final idx = int.tryParse(raw);
        if (idx != null && idx >= 0 && idx < SourceCodeLanguage.values.length) {
          return SourceCodeLanguage.values[idx];
        }
      }
      return SourceCodeLanguage.dart;
    }

    return MSource(
      id: base.id,
      name: base.name,
      baseUrl: base.baseUrl,
      lang: base.lang,
      isNsfw: base.isNsfw,
      iconUrl: base.iconUrl,
      version: base.version,
      versionLast: base.versionLast,
      itemType: base.itemType,
      repo: base.repo,
      hasUpdate: base.hasUpdate,
      managerId: base.managerId,
      supportsLatest: base.supportsLatest,
      supportsPopular: base.supportsPopular,
      sourceCode: json['sourceCode'],
      sourceCodeUrl: json['sourceCodeUrl'] ?? json['url'],
      headers: json['headers'],
      sourceCodeLanguage: isLnReader
          ? SourceCodeLanguage.lnreader
          : parseLang(json['sourceCodeLanguage']),
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final json = super.toJson();
    json['sourceCode'] = sourceCode;
    json['sourceCodeUrl'] = sourceCodeUrl;
    json['headers'] = headers;
    json['sourceCodeLanguage'] = sourceCodeLanguage.index;
    return json;
  }

  //bool get isTorrent => (typeSource?.toLowerCase() ?? "") == "torrent";

  m.MSource toMSource() {
    return m.MSource(
      id: id?.toNullInt() ?? 0,
      name: name,
      hasCloudflare: false,
      isFullData: true,
      lang: lang,
      baseUrl: baseUrl,
    );
  }
}

enum SourceCodeLanguage { dart, javascript, lnreader }
