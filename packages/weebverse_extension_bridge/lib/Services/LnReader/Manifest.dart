import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../Models/Source.dart';
import 'Models/Source.dart';

/// Parses an LNReader `plugins.min.json` manifest into [LSource]s.
///
/// The manifest is a flat JSON array of
/// `{id, name, site, lang, version, url, iconUrl, customCSS?}`; `url` is the
/// compiled plugin module and `customCSS` (rare) an extra stylesheet. Entries
/// without a `url` are skipped. Safe to run inside `compute()` — no I/O, no
/// state.
const _lnReaderLangMap = <String, String>{
  'english': 'en',
  'japanese': 'ja',
  'chinese': 'zh',
  'korean': 'ko',
  'spanish': 'es',
  'french': 'fr',
  'russian': 'ru',
  'indonesian': 'id',
  'portuguese': 'pt',
  'arabic': 'ar',
  'vietnamese': 'vi',
  'turkish': 'tr',
  'german': 'de',
  'italian': 'it',
  'polish': 'pl',
  'thai': 'th',
};

String? _normalizeLnLang(String? raw) {
  if (raw == null || raw.isEmpty) return raw;
  return _lnReaderLangMap[raw.trim().toLowerCase()] ?? raw.trim();
}

String? _resolveLnUrl(Uri? baseUri, String? raw) {
  if (raw == null || raw.isEmpty) return raw;
  if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
  return baseUri?.resolve(raw).toString() ?? raw;
}

List<Source> parseLnReaderManifest(String body, String repoUrl) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];

    final baseUri = Uri.tryParse(repoUrl);
    final sources = <Source>[];
    for (final raw in decoded) {
      if (raw is! Map) continue;
      final e = raw.cast<String, dynamic>();

      final rawScriptUrl = e['url']?.toString();
      if (rawScriptUrl == null || rawScriptUrl.isEmpty) continue;
      final scriptUrl = _resolveLnUrl(baseUri, rawScriptUrl);
      if (scriptUrl == null || scriptUrl.isEmpty) continue;

      final version = e['version']?.toString() ?? '1.0.0';

      sources.add(
        LSource(
          id: e['id']?.toString() ?? e['name']?.toString(),
          name: e['name']?.toString(),
          baseUrl: _resolveLnUrl(baseUri, e['site']?.toString()),
          lang: _normalizeLnLang(e['lang']?.toString()),
          isNsfw: e['nsfw'] == true || e['isNsfw'] == true,
          version: version,
          versionLast: version,
          iconUrl: _resolveLnUrl(baseUri, e['iconUrl']?.toString()),
          itemType: ItemType.novel,
          repo: repoUrl,
          sourceCodeUrl: scriptUrl,
          customCssUrl: _resolveLnUrl(baseUri, e['customCSS']?.toString()),
        ),
      );
    }
    return sources;
  } catch (e) {
    debugPrint('Failed to parse LNReader manifest from $repoUrl: $e');
    return const [];
  }
}
