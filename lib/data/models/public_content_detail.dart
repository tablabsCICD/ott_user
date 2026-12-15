import 'package:ott/data/models/content.dart';

/// Content types accepted by `GET api/forUser/public/Content/Detail`.
///
/// MOVIE, SERIES and SHORT_FILM live in `content_list`; MINI_SERIES lives in
/// `short_master`. Ids overlap between the two tables (MOVIE 7 and
/// MINI_SERIES 7 are different titles), so public catalogue data is always
/// identified by type + id ([cacheKey]), never by the id alone.
enum PublicContentType {
  movie('MOVIE'),
  series('SERIES'),
  shortFilm('SHORT_FILM'),
  miniSeries('MINI_SERIES');

  const PublicContentType(this.apiValue);

  final String apiValue;

  /// True for the `content_list` types (one id space).
  bool get isContentList => this != miniSeries;

  /// Parses the type spellings used by the APIs and the app
  /// (`MINI SERIES`, `MINI_SERIES`, `mini-series`, `short film`, ...).
  static PublicContentType? tryParse(String? value) {
    final v = (value ?? '').trim().toUpperCase().replaceAll(RegExp(r'[\s-]+'), '_');
    switch (v) {
      case 'MOVIE':
        return movie;
      case 'SERIES':
        return series;
      case 'SHORT_FILM':
      case 'SHORTFILM':
        return shortFilm;
      case 'MINI_SERIES':
      case 'MINISERIES':
        return miniSeries;
    }
    return null;
  }
}

/// `TYPE_ID`, e.g. `MOVIE_7` or `MINI_SERIES_7`.
String publicContentKey(PublicContentType type, int id) => '${type.apiValue}_$id';

/// Composite identity of a catalogue item that may come from either table.
/// Items whose type is unknown keep a separate key space so they can never
/// collide with a typed item.
String catalogueIdentity(Content content) {
  final type = PublicContentType.tryParse(content.type);
  final id = content.id;
  if (id == null) return 'UNKNOWN_${identityHashCode(content)}';
  return type == null ? 'UNTYPED_$id' : publicContentKey(type, id);
}

/// A cast or crew member in the public detail response. Only display fields:
/// no internal record id, no character name.
class PublicPerson {
  const PublicPerson({required this.name, this.role, this.image});

  final String name;
  final String? role;
  final String? image;

  static PublicPerson? tryParse(dynamic raw) {
    if (raw is String) {
      final name = _cleanString(raw);
      return name == null ? null : PublicPerson(name: name);
    }
    if (raw is! Map) return null;
    final name = _cleanString(raw['name']);
    if (name == null) return null;
    return PublicPerson(
      name: name,
      role: _cleanString(raw['role']),
      image: _cleanHttpsUrl(raw['image']),
    );
  }
}

/// Public metadata of one title. The endpoint returns this object directly
/// (no `success`/`data` envelope).
///
/// Not an entitlement: [isPaid] says the title is paid, not that the current
/// user bought it; for Mini-Series [price] / [coinsPerPart] are per part, not
/// the full-series purchase amount. Purchase, rental, gift and playback
/// state always come from the authenticated APIs.
class PublicContentDetail {
  const PublicContentDetail({
    required this.id,
    required this.type,
    required this.title,
    this.description,
    this.releaseDate,
    this.releaseTime,
    this.posterUrlList = const [],
    this.trailerUrl,
    this.trailerRuntime,
    this.durationSeconds,
    this.price,
    this.isPaid,
    this.coinsPerPart,
    this.rentlDuration,
    this.genreList = const [],
    this.languageList = const [],
    this.castList = const [],
    this.crewList = const [],
    this.lastModified,
  });

  final int id;
  final PublicContentType type;
  final String title;
  final String? description;
  final DateTime? releaseDate;
  final String? releaseTime;
  final List<String> posterUrlList;
  final String? trailerUrl;
  final int? trailerRuntime;
  final int? durationSeconds;
  final double? price;
  final bool? isPaid;
  final double? coinsPerPart;

  /// Backend spelling kept on purpose (`rentlDuration`).
  final String? rentlDuration;
  final List<String> genreList;
  final List<String> languageList;
  final List<PublicPerson> castList;
  final List<PublicPerson> crewList;

  /// Editorial modification time (ISO instant, UTC). Null when unknown.
  final DateTime? lastModified;

  String get cacheKey => publicContentKey(type, id);

  /// Rounded minutes, the unit the app's `Content.runtime` uses.
  int? get runtimeMinutes {
    final seconds = durationSeconds;
    if (seconds == null || seconds <= 0) return null;
    final minutes = (seconds / 60).round();
    return minutes < 1 ? 1 : minutes;
  }

  /// Null when the payload is not a usable detail object (missing id,
  /// unknown type, missing title, or an enveloped response).
  /// [fallbackType] is used only when the payload has no `type`.
  static PublicContentDetail? tryParse(
    dynamic json, {
    PublicContentType? fallbackType,
  }) {
    if (json is! Map) return null;
    if (json.containsKey('success') || json.containsKey('data')) return null;
    // Lists name it contentId, the detail object id.
    final id = _asInt(json['id'] ?? json['contentId']);
    final title = _cleanString(json['title']);
    final type = PublicContentType.tryParse(json['type']?.toString()) ?? fallbackType;
    if (id == null || id <= 0 || title == null || type == null) return null;

    return PublicContentDetail(
      id: id,
      type: type,
      title: title,
      description: _cleanString(json['description']),
      releaseDate: _asDate(json['releaseDate']),
      releaseTime: _cleanString(json['releaseTime']),
      // Mini-Series records carry a single posterUrl.
      posterUrlList: [
        ..._stringList(json['posterUrlList']),
        ..._stringList(json['posterUrl']),
      ]
          .map(_cleanHttpsUrl)
          .whereType<String>()
          .toSet()
          .toList(),
      trailerUrl: _cleanHttpsUrl(json['trailerUrl']),
      trailerRuntime: _asInt(json['trailerRuntime']),
      durationSeconds: _asInt(json['durationSeconds']),
      price: _asDouble(json['price']),
      isPaid: json['isPaid'] is bool ? json['isPaid'] as bool : null,
      coinsPerPart: _asDouble(json['coinsPerPart']),
      rentlDuration: _cleanString(json['rentlDuration']),
      genreList: _stringList(json['genreList']),
      languageList: _stringList(json['languageList']),
      castList: _people(json['castList']),
      crewList: _people(json['crewList']),
      lastModified: _asInstant(json['lastModified']),
    );
  }

  /// The existing app model, for the existing screens and cards. Only public
  /// fields are set; revenue, gift and user fields stay null.
  Content toContent() {
    final directors = crewList
        .where((p) => (p.role ?? '').toLowerCase().contains('director'))
        .map((p) => p.name)
        .toList();
    final date = releaseDate;
    return Content(
      id: id,
      type: type == PublicContentType.miniSeries ? 'MINI SERIES' : type.apiValue,
      title: title,
      description: description,
      releaseDate: date == null
          ? null
          : '${date.year.toString().padLeft(4, '0')}-'
              '${date.month.toString().padLeft(2, '0')}-'
              '${date.day.toString().padLeft(2, '0')}',
      posterUrlList: posterUrlList,
      trailerUrl: type == PublicContentType.miniSeries ? null : trailerUrl,
      runtime: runtimeMinutes,
      // Mini-Series public price is coins per part: not shown as a price.
      price: type == PublicContentType.miniSeries ? null : price,
      rentlDuration: rentlDuration,
      genreList: genreList,
      languageList: languageList.map((l) => LanguageList(language: l)).toList(),
      castList: castList.map((p) => p.name).toList(),
      directorList: directors,
    );
  }
}

// ----------------------------------------------------------------- helpers

String? _cleanString(dynamic value) {
  if (value == null) return null;
  final s = value.toString().trim();
  if (s.isEmpty) return null;
  const placeholders = {'null', 'none', 'undefined', 'nan'};
  return placeholders.contains(s.toLowerCase()) ? null : s;
}

/// Public asset URLs only: https, no credentials. The backend may also
/// reject query/fragment URLs; such URLs are dropped here rather than
/// requested (they are not clean public assets).
String? _cleanHttpsUrl(dynamic value) {
  final s = _cleanString(value);
  if (s == null) return null;
  final uri = Uri.tryParse(s);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
  if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return null;
  return s;
}

int? _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.round() : null;
  if (value is String) {
    final s = value.trim();
    return int.tryParse(s) ?? double.tryParse(s)?.round();
  }
  return null;
}

double? _asDouble(dynamic value) {
  if (value is num) return value.isFinite ? value.toDouble() : null;
  if (value is String) return double.tryParse(value.trim());
  return null;
}

DateTime? _asDate(dynamic value) {
  final s = _cleanString(value);
  if (s == null) return null;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
  if (match == null) return null;
  final y = int.parse(match.group(1)!);
  final m = int.parse(match.group(2)!);
  final d = int.parse(match.group(3)!);
  final date = DateTime.utc(y, m, d);
  // Reject rolled-over dates such as 2026-02-31.
  return (date.year == y && date.month == m && date.day == d) ? date : null;
}

DateTime? _asInstant(dynamic value) {
  final s = _cleanString(value);
  if (s == null || !s.contains('T')) return null;
  final hasZone = s.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(s);
  if (!hasZone) return null;
  return DateTime.tryParse(s)?.toUtc();
}

List<String> _stringList(dynamic value) {
  if (value is String) {
    final s = _cleanString(value);
    return s == null ? const [] : [s];
  }
  if (value is! List) return const [];
  final out = <String>[];
  for (final item in value) {
    final s = item is Map
        ? _cleanString(item['name'] ?? item['language'] ?? item['url'])
        : _cleanString(item);
    if (s != null && !out.contains(s)) out.add(s);
  }
  return out;
}

List<PublicPerson> _people(dynamic value) {
  if (value is! List) return const [];
  // Production lists repeat the same person many times; keep one per
  // name + role.
  final seen = <String>{};
  return value
      .map(PublicPerson.tryParse)
      .whereType<PublicPerson>()
      .where((p) => seen.add('${p.name.toLowerCase()}|${(p.role ?? '').toLowerCase()}'))
      .toList();
}
