// InnerTube (music.youtube.com, WEB_REMIX) response parsers.
// verified November 2026 against live responses; fixtures in
// test/fixtures/innertube/. Change a parser only after capturing the new
// shape - never from memory.
//
// Rules (docs/online/09-data-display.md): artist/album are identified by
// their links, never by position; a field the response does not name stays
// null (never "Unknown").

import 'package:looper_player/features/library/domain/models/models.dart';

/// An online song as listed by search, radio, home or a collection page.
class OnlineSong {
  const OnlineSong({
    required this.videoId,
    required this.title,
    this.artist,
    this.album,
    this.durationMs,
    this.thumbnail,
    this.videoType,
    this.year,
    this.plays,
  });

  final String videoId;
  final String title;
  final String? artist;
  final String? album;
  final int? durationMs;
  final String? thumbnail;

  /// `MUSIC_VIDEO_TYPE_ATV` (the album audio), `_OMV` (official video),
  /// `_UGC` (a fan upload) or `_PODCAST_EPISODE`; null when not stated.
  final String? videoType;

  /// Release year, only where the response states it.
  final int? year;

  /// How often the song has been played ("189M plays" in its row), only
  /// where the response states it. Search rows carry it in a third
  /// column. Null means YouTube did not say.
  final int? plays;

  /// The album recording: its timing matches album-timed lyrics.
  bool get isAlbumAudio => videoType == videoTypeAlbum;

  /// An official music video or a fan upload, as opposed to the album
  /// audio. Prism's `isVideo`: the same two types.
  bool get isVideo =>
      videoType == videoTypeOfficial || videoType == videoTypeFanUpload;

  String get path => 'yt:$videoId';

  /// An unsaved [Song] row for this song (the path is its identity).
  Song toSong() => Song()
    ..path = path
    ..title = title
    ..artist = artist
    ..album = album
    ..duration = durationMs
    ..artPath = thumbnail
    ..year = year
    ..dateAdded = DateTime.now();

  Map<String, dynamic> toJson() => {
    'v': videoId,
    't': title,
    'a': artist,
    'al': album,
    'd': durationMs,
    'th': thumbnail,
    if (videoType != null) 'vt': videoType,
    if (year != null) 'y': year,
    if (plays != null) 'p': plays,
  };

  static OnlineSong? fromJson(Object? j) {
    if (j is! Map || j['v'] is! String || j['t'] is! String) return null;
    return OnlineSong(
      videoId: j['v'] as String,
      title: j['t'] as String,
      artist: j['a'] as String?,
      album: j['al'] as String?,
      durationMs: j['d'] as int?,
      thumbnail: j['th'] as String?,
      videoType: j['vt'] as String?,
      year: j['y'] as int?,
      plays: j['p'] as int?,
    );
  }
}

const videoTypeAlbum = 'MUSIC_VIDEO_TYPE_ATV';
const videoTypeOfficial = 'MUSIC_VIDEO_TYPE_OMV';
const videoTypeFanUpload = 'MUSIC_VIDEO_TYPE_UGC';
const videoTypePodcast = 'MUSIC_VIDEO_TYPE_PODCAST_EPISODE';

/// The first number in [text] with its size word ("189M plays",
/// "189 M reproducciones", "7963만회 재생", "79 Mio. Wiedergaben",
/// "443.157 Aufrufe"); 0 when there's none. (Prism's SearchRank.count.)
int countNumber(String text) {
  final m = _countRegex.firstMatch(text);
  if (m == null) return 0;
  final raw = m.group(1)!;
  // "72,5" / "7.25" are decimals, "789 000" / "1,234" thousands.
  final dec = RegExp(r'[.,](\d{1,2})$').firstMatch(raw);
  double? number;
  if (dec != null) {
    final head = raw
        .substring(0, raw.length - dec.group(0)!.length)
        .replaceAll(RegExp(r'[., ]'), '');
    number = double.tryParse('$head.${dec.group(1)}');
  } else {
    number = double.tryParse(raw.replaceAll(RegExp(r'[., ]'), ''));
  }
  if (number == null) return 0;
  final unit = m.group(2)!.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
  var mult = 1.0;
  for (final e in _countUnits.entries) {
    if (unit.startsWith(e.key)) {
      mult = e.value;
      break;
    }
  }
  return (number * mult).toInt();
}

// Letters plus combining marks: Thai "ล้าน" and Hindi "लाख" carry vowel
// signs. Checked in order by prefix: longer words before the shorter
// ones they start with ("mil" before "mi", "mln" before "m").
final _countRegex = RegExp(
  r'(\d[\d., ]*\d|\d)\s*([\p{L}\p{M}.]*)',
  unicode: true,
);

const _countUnits = <String, double>{
  'mrd': 1e9,
  'bn': 1e9,
  '億': 1e8,
  '亿': 1e8,
  '억': 1e8,
  'crore': 1e7,
  'क': 1e7,
  'lakh': 1e5,
  'लाख': 1e5,
  'mil': 1e3,
  'mio': 1e6,
  'mln': 1e6,
  'млн': 1e6,
  'mn': 1e6,
  'mi': 1e6,
  'jt': 1e6,
  'tr': 1e6,
  'ล้าน': 1e6,
  'مليون': 1e6,
  'ألف': 1e3,
  '萬': 1e4,
  '万': 1e4,
  '만': 1e4,
  'тыс': 1e3,
  'тис': 1e3,
  'tys': 1e3,
  'tsd': 1e3,
  'rb': 1e3,
  'k': 1e3,
  'm': 1e6,
  'b': 1e9,
};

enum CollectionKind { album, playlist, artist }

enum MixKind {
  songRadio,
  playlistRadio,
  artistRadio,
  artistShuffle,
  personalMix,
  editorialPlaylist,
}

enum ShelfKind {
  regular,
  discover,
  guestQuickPicks,
  guestRadio,
  guestBecause,
  guestSimilar,
  guestMoreFrom,
  guestTrending,
}

enum OnlineShelfType {
  heroSpotlight,
  multiRowTracks,
  standardCards,
  genreGrid,
  artistCircles,
  speedDial,
  videoCards,
  discoverCards,
  featuredRelease,
  playlistPreview,
  mixCards,
}

MixKind? mixKindFromId(String? browseId) {
  if (browseId == null) return null;
  var id = browseId;
  if (id.startsWith('VL')) id = id.substring(2);
  if (id.startsWith('RDAMVM')) return MixKind.songRadio;
  if (id.startsWith('RDAMPL')) return MixKind.playlistRadio;
  if (id.startsWith('RDEM')) return MixKind.artistRadio;
  if (id.startsWith('RDAO')) return MixKind.artistShuffle;
  if (id.startsWith('RDTMAK')) return MixKind.personalMix;
  if (id.startsWith('RDCLAK')) return MixKind.editorialPlaylist;
  return null;
}

bool isRadioStation(String? browseId, [String? title]) {
  final kind = mixKindFromId(browseId);
  return kind != null && kind != MixKind.editorialPlaylist;
}

OnlineShelfType classifyShelf(OnlineShelf shelf) {
  // 1. Explicit shelf type (our own shelves)
  if (shelf.shelfType != null) {
    return shelf.shelfType!;
  }

  // 2. Pure artist collections
  if (shelf.collections.isNotEmpty &&
      shelf.collections.every((c) => c.kind == CollectionKind.artist)) {
    return OnlineShelfType.artistCircles;
  }

  // 3. Mood/genre activity hub chips
  if (shelf.renderer == 'musicNavigationButtonRenderer' ||
      (shelf.collections.isNotEmpty &&
          shelf.collections.every(
            (c) =>
                c.browseId.startsWith('FEmusic_moods_and_genres') ||
                c.browseId.startsWith('FEmusic_genre') ||
                c.browseId.startsWith('FEmusic_workout') ||
                c.browseId.startsWith('FEmusic_focus') ||
                c.browseId.startsWith('FEmusic_party'),
          ))) {
    return OnlineShelfType.genreGrid;
  }

  // 4. Quick picks / track list rows
  if (shelf.renderer == 'musicResponsiveListItemRenderer' ||
      (shelf.songs.isNotEmpty && shelf.collections.isEmpty)) {
    return OnlineShelfType.multiRowTracks;
  }

  // 5. Immersive carousel or >= 60% stations
  if (shelf.renderer == 'musicImmersiveCarouselShelfRenderer') {
    return OnlineShelfType.heroSpotlight;
  }
  if (shelf.collections.isNotEmpty) {
    final stationCount = shelf.collections.where((c) => c.isRadio).length;
    if (stationCount / shelf.collections.length >= 0.6) {
      return OnlineShelfType.heroSpotlight;
    }
  }

  // 6. Otherwise standard cards
  return OnlineShelfType.standardCards;
}

String cleanMixTitle(String raw) {
  var t = raw.trim();
  final lower = t.toLowerCase();
  if (lower.startsWith('mix - ')) {
    t = t.substring(6).trim();
  } else if (lower.startsWith('mix: ')) {
    t = t.substring(5).trim();
  } else if (lower.startsWith('radio: ')) {
    t = t.substring(7).trim();
  } else if (lower.endsWith(' mix')) {
    t = t.substring(0, t.length - 4).trim();
  } else if (lower.endsWith(' radio')) {
    t = t.substring(0, t.length - 6).trim();
  }
  return t.isEmpty ? raw.trim() : t;
}

String mixTitle(OnlineCollection c) {
  if (c.mixKind == null || c.mixKind == MixKind.editorialPlaylist) {
    return c.title;
  }
  return cleanMixTitle(c.title);
}

String? cleanMixSubtitle(
  String rawTitle,
  String? rawSubtitle, {
  String? browseId,
  List<String> artists = const [],
}) {
  final cleanT = cleanMixTitle(rawTitle).toLowerCase();
  String normalize(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'\b(mix|radio)\b', caseSensitive: false), '')
      .replaceAll(RegExp(r'[\s•\-]+'), ' ')
      .trim();

  final normT = normalize(cleanT);
  final normS = rawSubtitle != null ? normalize(rawSubtitle) : '';

  if (normS.isNotEmpty && normS != normT) {
    var sub = rawSubtitle!.trim();
    if (sub.startsWith('Mix • ')) sub = sub.substring(6).trim();
    if (sub.startsWith('Mix - ')) sub = sub.substring(6).trim();
    if (sub.startsWith('Radio • ')) sub = sub.substring(8).trim();
    return sub;
  }

  if (artists.isNotEmpty) {
    return artists.take(3).join(', ');
  }

  final kind = mixKindFromId(browseId);
  return switch (kind) {
    MixKind.songRadio => 'Endless Radio • Based on track',
    MixKind.artistRadio ||
    MixKind.artistShuffle => 'Artist Station • Complete catalog & similar',
    MixKind.personalMix => 'Made for you',
    MixKind.editorialPlaylist => 'Curated Blend • Dynamic flow',
    MixKind.playlistRadio => 'Endless Radio • Based on playlist',
    null => null,
  };
}

/// An album, playlist or artist card.
class OnlineCollection {
  const OnlineCollection({
    required this.browseId,
    required this.title,
    required this.kind,
    this.subtitle,
    this.thumbnail,
    this.mixKind,
    this.artists = const [],
    bool? isRadio,
  }) : _explicitRadio = isRadio;

  final String browseId;
  final String title;
  final CollectionKind kind;
  final String? subtitle;
  final String? thumbnail;
  final MixKind? mixKind;
  final List<String> artists;
  final bool? _explicitRadio;

  bool get isRadio =>
      _explicitRadio ??
      (mixKind != null && mixKind != MixKind.editorialPlaylist);

  OnlineCollection copyWith({
    String? browseId,
    String? title,
    CollectionKind? kind,
    String? subtitle,
    String? thumbnail,
    MixKind? mixKind,
    List<String>? artists,
    bool? isRadio,
  }) => OnlineCollection(
    browseId: browseId ?? this.browseId,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    subtitle: subtitle ?? this.subtitle,
    thumbnail: thumbnail ?? this.thumbnail,
    mixKind: mixKind ?? this.mixKind,
    artists: artists ?? this.artists,
    isRadio: isRadio ?? this.isRadio,
  );

  Map<String, dynamic> toJson() => {
    'b': browseId,
    't': title,
    'k': kind.name,
    if (subtitle != null) 's': subtitle,
    if (thumbnail != null) 'th': thumbnail,
    if (mixKind != null) 'mk': mixKind!.name,
    if (artists.isNotEmpty) 'ar': artists,
    if (isRadio) 'r': true,
  };

  static OnlineCollection? fromJson(Object? j) {
    if (j is! Map || j['b'] is! String || j['t'] is! String) return null;
    final kind = CollectionKind.values.where((k) => k.name == j['k']);
    if (kind.isEmpty) return null;
    final mkName = j['mk'] as String?;
    final mk = mkName != null
        ? MixKind.values.where((k) => k.name == mkName).firstOrNull
        : mixKindFromId(j['b'] as String?);
    return OnlineCollection(
      browseId: j['b'] as String,
      title: j['t'] as String,
      kind: kind.first,
      subtitle: j['s'] as String?,
      thumbnail: j['th'] as String?,
      mixKind: mk,
      artists: [for (final a in (j['ar'] as List? ?? const [])) a.toString()],
      isRadio:
          j['r'] as bool? ?? (mk != null && mk != MixKind.editorialPlaylist),
    );
  }
}

/// A titled row of songs and/or cards.
class OnlineShelf {
  const OnlineShelf(
    this.title, {
    this.songs = const [],
    this.collections = const [],
    this.moreBrowseId,
    this.moreParams,
    this.shelfType,
    this.kind = ShelfKind.regular,
    this.args = const [],
    this.renderer,
    this.itemsPerColumn,
  });
  final String title;
  final List<OnlineSong> songs;
  final List<OnlineCollection> collections;

  /// Where "View all" opens the whole list: the shelf's own "More" link,
  /// a library list, or a playlist (`VL...`). Null: the row is the list.
  final String? moreBrowseId;
  final String? moreParams;
  final OnlineShelfType? shelfType;
  final ShelfKind kind;
  final List<String> args;
  final String? renderer;
  final int? itemsPerColumn;

  OnlineShelfType get type => shelfType ?? classifyShelf(this);

  bool get isEmpty => songs.isEmpty && collections.isEmpty;

  OnlineShelf copyWith({
    String? title,
    List<OnlineSong>? songs,
    List<OnlineCollection>? collections,
    String? moreBrowseId,
    String? moreParams,
    OnlineShelfType? shelfType,
    ShelfKind? kind,
    List<String>? args,
    String? renderer,
    int? itemsPerColumn,
  }) => OnlineShelf(
    title ?? this.title,
    songs: songs ?? this.songs,
    collections: collections ?? this.collections,
    moreBrowseId: moreBrowseId ?? this.moreBrowseId,
    moreParams: moreParams ?? this.moreParams,
    shelfType: shelfType ?? this.shelfType,
    kind: kind ?? this.kind,
    args: args ?? this.args,
    renderer: renderer ?? this.renderer,
    itemsPerColumn: itemsPerColumn ?? this.itemsPerColumn,
  );

  Map<String, dynamic> toJson() => {
    't': title,
    's': [for (final s in songs) s.toJson()],
    'c': [for (final c in collections) c.toJson()],
    if (moreBrowseId != null) 'mb': moreBrowseId,
    if (moreParams != null) 'mp': moreParams,
    if (shelfType != null) 'st': shelfType!.name,
    if (kind != ShelfKind.regular) 'sk': kind.name,
    if (args.isNotEmpty) 'ka': args,
    if (renderer != null) 'rr': renderer,
    if (itemsPerColumn != null) 'ipc': itemsPerColumn,
  };

  static OnlineShelf? fromJson(Object? j) {
    if (j is! Map || j['t'] is! String) return null;
    final stName = j['st'] as String?;
    final st = stName != null
        ? OnlineShelfType.values.where((e) => e.name == stName).firstOrNull
        : null;
    final skName = j['sk'] as String?;
    final sk = skName != null
        ? ShelfKind.values.where((e) => e.name == skName).firstOrNull ??
              ShelfKind.regular
        : ShelfKind.regular;
    final ka = [
      for (final a in (j['ka'] as List? ?? j['ska'] as List? ?? const []))
        a.toString(),
    ];
    final rr = j['rr'] as String?;
    final ipc = j['ipc'] as int?;

    return OnlineShelf(
      j['t'] as String,
      songs: [
        for (final s in (j['s'] as List? ?? const [])) ?OnlineSong.fromJson(s),
      ],
      collections: [
        for (final c in (j['c'] as List? ?? const []))
          ?OnlineCollection.fromJson(c),
      ],
      moreBrowseId: j['mb'] as String?,
      moreParams: j['mp'] as String?,
      shelfType: st,
      kind: sk,
      args: ka,
      renderer: rr,
      itemsPerColumn: ipc,
    );
  }
}

/// Pure layout pass (Doc 22 §6.3): at most 2 heroes and 2 song lists,
/// varied styles for the rest, and no two neighbouring shelves in the
/// same style.
List<OnlineShelf> applyFeedLayoutPass(List<OnlineShelf> shelves) {
  final typed = <OnlineShelf>[];
  var heroCount = 0;
  var trackListCount = 0;
  var songStyleIndex = 0;
  var cardShelfCount = 0;
  OnlineShelfType? previous;

  for (final shelf in shelves) {
    final base = shelf.type;
    final cs = shelf.collections;
    // Styles this shelf can take, most preferred first.
    final List<OnlineShelfType> options;
    if (base == OnlineShelfType.heroSpotlight) {
      options = [
        if (heroCount < 2) OnlineShelfType.heroSpotlight,
        OnlineShelfType.standardCards,
      ];
    } else if (base == OnlineShelfType.multiRowTracks &&
        shelf.songs.isNotEmpty) {
      final rotating = [
        if (_isVideoShelf(shelf)) OnlineShelfType.videoCards,
        if (shelf.songs.length >= 9) OnlineShelfType.speedDial,
        OnlineShelfType.discoverCards,
      ];
      final start = songStyleIndex++ % rotating.length;
      options = [
        if (trackListCount < 2) OnlineShelfType.multiRowTracks,
        ...rotating.skip(start),
        ...rotating.take(start),
      ];
    } else if (base == OnlineShelfType.standardCards &&
        cs.isNotEmpty &&
        shelf.songs.isEmpty) {
      final rich = cs.every((c) => c.kind == CollectionKind.album)
          ? OnlineShelfType.featuredRelease
          : cs.every((c) => c.kind == CollectionKind.playlist && !c.isRadio)
          ? OnlineShelfType.playlistPreview
          : cs.every((c) => c.isRadio)
          ? OnlineShelfType.mixCards
          : null;
      // Every second card shelf prefers the richer style.
      options = cardShelfCount++ % 2 == 1
          ? [?rich, OnlineShelfType.standardCards]
          : [OnlineShelfType.standardCards, ?rich];
    } else {
      options = [base];
    }
    final type = options.firstWhere(
      (t) => t != previous,
      orElse: () => options.first,
    );
    if (type == OnlineShelfType.heroSpotlight) heroCount++;
    if (type == OnlineShelfType.multiRowTracks) trackListCount++;
    previous = type;
    typed.add(type == base ? shelf : shelf.copyWith(shelfType: type));
  }
  return _spreadStyles(typed);
}

/// Keeps the order, but when a shelf would sit under one of the same
/// style, the next shelf of another style moves up between them.
List<OnlineShelf> _spreadStyles(List<OnlineShelf> shelves) {
  final rest = [...shelves];
  final out = <OnlineShelf>[];
  while (rest.isNotEmpty) {
    final i = rest.indexWhere((s) => out.isEmpty || s.type != out.last.type);
    out.add(rest.removeAt(i < 0 ? 0 : i));
  }
  return out;
}

/// Most of the songs are music videos (wide thumbnails).
bool _isVideoShelf(OnlineShelf shelf) {
  final videos = shelf.songs
      .where((s) => s.videoType != null && s.videoType != videoTypeAlbum)
      .length;
  return videos * 2 > shelf.songs.length;
}

/// Deduplicates browseIds and videoIds across shelves (Doc 22 §6.4).
List<OnlineShelf> deduplicateShelves(List<OnlineShelf> shelves) {
  final seenBrowseIds = <String>{};
  final seenSongIds = <String>{};
  final result = <OnlineShelf>[];

  for (final shelf in shelves) {
    final dedupedCollections = shelf.collections
        .where((c) => seenBrowseIds.add(c.browseId))
        .toList();

    final dedupedSongs = shelf.songs
        .where((s) => seenSongIds.add(s.videoId))
        .toList();

    final totalItems = dedupedCollections.length + dedupedSongs.length;
    if (totalItems >= 3) {
      result.add(
        shelf.copyWith(collections: dedupedCollections, songs: dedupedSongs),
      );
    }
  }
  return result;
}

/// An album, playlist or artist page: header, its main song list and the
/// carousels under it.
class OnlinePage {
  const OnlinePage({
    required this.title,
    this.subtitle,
    this.thumbnail,
    this.songs = const [],
    this.shelves = const [],
    this.continuation,
    this.moreSongsBrowseId,
    this.moreSongsParams,
    this.cached = false,
  });
  final String title;
  final String? subtitle;
  final String? thumbnail;
  final List<OnlineSong> songs;
  final List<OnlineShelf> shelves;
  final String? continuation;
  final String? moreSongsBrowseId;
  final String? moreSongsParams;

  /// True when this page came from the on-disk page cache
  /// ([OnlinePageCache]) because the network fetch failed, not from
  /// YouTube Music. Only its downloaded songs can play.
  final bool cached;
}

// ---------------------------------------------------------------- helpers

/// Every object stored under [key] anywhere below [node], in document order.
List<Map<String, dynamic>> findAll(Object? node, String key) {
  final out = <Map<String, dynamic>>[];
  void walk(Object? n) {
    if (n is Map) {
      for (final e in n.entries) {
        if (e.key == key && e.value is Map) {
          out.add((e.value as Map).cast<String, dynamic>());
        }
        walk(e.value);
      }
    } else if (n is List) {
      for (final v in n) {
        walk(v);
      }
    }
  }

  walk(node);
  return out;
}

Object? _at(Object? node, List<Object> path) {
  var n = node;
  for (final p in path) {
    if (p is String && n is Map) {
      n = n[p];
    } else if (p is int && n is List && p < n.length) {
      n = n[p];
    } else {
      return null;
    }
  }
  return n;
}

List<Map<String, dynamic>> _runs(Object? text) => [
  for (final r in (_at(text, ['runs']) as List? ?? const []))
    if (r is Map) r.cast<String, dynamic>(),
];

/// Text of a `{simpleText}` or `{runs: [...]}` object.
String? runText(Object? text) {
  final simple = _at(text, ['simpleText']);
  if (simple is String) return simple.isEmpty ? null : simple;
  final joined = _runs(text).map((r) => r['text'] ?? '').join();
  return joined.isEmpty ? null : joined;
}

String? _pageType(Map<String, dynamic> run) =>
    _at(run, [
          'navigationEndpoint',
          'browseEndpoint',
          'browseEndpointContextSupportedConfigs',
          'browseEndpointContextMusicConfig',
          'pageType',
        ])
        as String?;

String? _browseId(Map<String, dynamic> run) =>
    _at(run, ['navigationEndpoint', 'browseEndpoint', 'browseId']) as String?;

bool _isArtistRun(Map<String, dynamic> r) {
  final type = _pageType(r);
  if (type != null) {
    return type == 'MUSIC_PAGE_TYPE_ARTIST' ||
        type == 'MUSIC_PAGE_TYPE_USER_CHANNEL';
  }
  return _browseId(r)?.startsWith('UC') ?? false;
}

bool _isAlbumRun(Map<String, dynamic> r) {
  final type = _pageType(r);
  if (type != null) return type == 'MUSIC_PAGE_TYPE_ALBUM';
  return _browseId(r)?.startsWith('MPRE') ?? false;
}

/// The row's own `musicVideoType` (its play link first: menu items carry
/// other links).
String? _videoType(Map<String, dynamic> r) {
  const cfg = [
    'watchEndpointMusicSupportedConfigs',
    'watchEndpointMusicConfig',
  ];
  final own = _at(r, [
    'navigationEndpoint',
    'watchEndpoint',
    ...cfg,
    'musicVideoType',
  ]);
  if (own is String) return own;
  for (final area in [r['overlay'], r['flexColumns']]) {
    final t = findAll(
      area,
      'watchEndpointMusicConfig',
    ).firstOrNull?['musicVideoType'];
    if (t is String) return t;
  }
  return null;
}

final _year = RegExp(r'^(19|20)\d{2}$');

final _durationRe = RegExp(r'^(\d+):(\d{2})(?::(\d{2}))?$');

/// "3:45" / "1:02:03" to milliseconds.
int? parseDuration(String? text) {
  final m = _durationRe.firstMatch(text?.trim() ?? '');
  if (m == null) return null;
  final a = int.parse(m[1]!), b = int.parse(m[2]!);
  final c = m[3] == null ? null : int.parse(m[3]!);
  final secs = c == null ? a * 60 + b : a * 3600 + b * 60 + c;
  return secs * 1000;
}

/// The largest thumbnail, upsized when it is a resizable Google image.
String? bestThumbnail(Object? node) {
  final lists = findAll({'x': node}, 'thumbnail');
  List? thumbs;
  for (final t in lists) {
    final l = t['thumbnails'];
    if (l is List && l.isNotEmpty) {
      thumbs = l;
      break;
    }
  }
  thumbs ??= _at(node, ['thumbnails']) as List?;
  if (thumbs == null || thumbs.isEmpty) return null;
  final url = (thumbs.last as Map?)?['url'] as String?;
  if (url == null) return null;
  final big = url.replaceFirst(RegExp(r'=w\d+-h\d+'), '=w544-h544');
  return big.startsWith('//') ? 'https:$big' : big;
}

/// Artist names from runs, joined the way the response joins them
/// (", " / " & "), stopping at the first " • " separator after an artist.
String? _artistsFrom(List<Map<String, dynamic>> runs) {
  final names = [
    for (final r in runs)
      if (_isArtistRun(r)) r['text'] as String,
  ];
  return names.isEmpty ? null : names.join(', ');
}

// ----------------------------------------------------------------- items

/// A `musicResponsiveListItemRenderer` row as a song, or null when the row
/// is not playable (an artist or album row).
OnlineSong? songFromListItem(
  Map<String, dynamic> r, {
  String? albumFallback,
  String? thumbFallback,
  String? artistFallback,
}) {
  final videoId =
      _at(r, ['playlistItemData', 'videoId']) as String? ??
      findAll(r['overlay'], 'watchEndpoint').firstOrNull?['videoId']
          as String? ??
      _at(r, ['navigationEndpoint', 'watchEndpoint', 'videoId']) as String?;
  if (videoId == null) return null;
  final type = _videoType(r);
  // Podcast "episodes" are channel reuploads, not songs.
  if (type == videoTypePodcast) return null;

  final columns = [
    for (final c in (r['flexColumns'] as List? ?? const []))
      _at(c, ['musicResponsiveListItemFlexColumnRenderer', 'text']),
  ];
  if (columns.isEmpty) return null;
  final title = runText(columns.first);
  if (title == null) return null;

  final restRuns = [for (final c in columns.skip(1)) ..._runs(c)];
  final albumRun = restRuns.where(_isAlbumRun).firstOrNull;
  int? duration;
  for (final c in (r['fixedColumns'] as List? ?? const [])) {
    duration ??= parseDuration(
      runText(_at(c, ['musicResponsiveListItemFixedColumnRenderer', 'text'])),
    );
  }
  for (final run in restRuns) {
    duration ??= parseDuration(run['text'] as String?);
  }
  // How often it's been played: a song row's own third column ("189M
  // plays"). Search rows carry it. The column is a text node (a Map),
  // never a bare string: casting it (`c as String?`) threw on every row
  // with a third column, which killed the whole online search in v3.2.21
  // (see mochy_search.dart).
  int? plays;
  for (final c in columns.skip(2)) {
    final text = runText(c);
    if (text == null || !text.contains(RegExp(r'\d'))) continue;
    final n = countNumber(text);
    if (n > 0) {
      plays = n;
      break;
    }
  }

  return OnlineSong(
    videoId: videoId,
    title: title,
    artist: _artistsFrom(restRuns) ?? artistFallback,
    album: albumRun?['text'] as String? ?? albumFallback,
    durationMs: duration,
    thumbnail: bestThumbnail(r['thumbnail']) ?? thumbFallback,
    videoType: type,
    plays: plays,
  );
}

CollectionKind? _kindFor(String? pageType, String browseId) {
  switch (pageType) {
    case 'MUSIC_PAGE_TYPE_ALBUM':
      return CollectionKind.album;
    case 'MUSIC_PAGE_TYPE_PLAYLIST':
      return CollectionKind.playlist;
    case 'MUSIC_PAGE_TYPE_ARTIST':
      return CollectionKind.artist;
  }
  if (pageType != null) return null;
  if (browseId.startsWith('MPRE')) return CollectionKind.album;
  if (browseId.startsWith('VL')) return CollectionKind.playlist;
  if (browseId.startsWith('UC')) return CollectionKind.artist;
  return null;
}

OnlineCollection? _collection(
  Map<String, dynamic>? endpointHolder,
  String? title,
  String? subtitle,
  Object? thumbNode, {
  List<String> artists = const [],
}) {
  final browse = _at(endpointHolder, ['navigationEndpoint', 'browseEndpoint']);
  var id = browse is Map ? browse['browseId'] as String? : null;
  if (id == null) {
    final watchPlaylist = _at(endpointHolder, [
      'navigationEndpoint',
      'watchPlaylistEndpoint',
    ]);
    if (watchPlaylist is Map) {
      id = watchPlaylist['playlistId'] as String?;
    }
  }
  if (id == null) {
    final watch = _at(endpointHolder, ['navigationEndpoint', 'watchEndpoint']);
    if (watch is Map) {
      id = watch['playlistId'] as String?;
    }
  }
  if (id == null || title == null) return null;

  final kind =
      _kindFor(
        _at(browse, [
              'browseEndpointContextSupportedConfigs',
              'browseEndpointContextMusicConfig',
              'pageType',
            ])
            as String?,
        id,
      ) ??
      (id.startsWith('RD') || id.startsWith('VL')
          ? CollectionKind.playlist
          : null);
  if (kind == null) return null;

  final mk = mixKindFromId(id);

  return OnlineCollection(
    browseId: id,
    title: title,
    kind: kind,
    subtitle: subtitle,
    thumbnail: bestThumbnail(thumbNode),
    mixKind: mk,
    artists: artists,
  );
}

/// A list row that opens an album/playlist/artist (search results).
OnlineCollection? collectionFromListItem(Map<String, dynamic> r) {
  final columns = [
    for (final c in (r['flexColumns'] as List? ?? const []))
      runText(_at(c, ['musicResponsiveListItemFlexColumnRenderer', 'text'])),
  ];
  return _collection(
    r,
    columns.firstOrNull,
    columns.skip(1).whereType<String>().join(' • ').ifEmptyNull,
    r['thumbnail'],
  );
}

/// A `musicTwoRowItemRenderer` card: a song when it plays directly,
/// otherwise a collection.
(OnlineSong?, OnlineCollection?) _twoRow(Map<String, dynamic> r) {
  final title = runText(r['title']);
  final subtitleRuns = _runs(r['subtitle']);
  final subtitle = runText(r['subtitle']);
  final artists =
      _artistsFrom(
        subtitleRuns,
      )?.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList() ??
      const [];

  final videoId =
      _at(r, ['navigationEndpoint', 'watchEndpoint', 'videoId']) as String?;
  final playlistId =
      _at(r, ['navigationEndpoint', 'watchEndpoint', 'playlistId'])
          as String? ??
      _at(r, ['navigationEndpoint', 'watchPlaylistEndpoint', 'playlistId'])
          as String?;

  if (videoId != null && playlistId == null && title != null) {
    return (
      OnlineSong(
        videoId: videoId,
        title: title,
        artist: _artistsFrom(subtitleRuns),
        thumbnail: bestThumbnail(r['thumbnailRenderer']),
      ),
      null,
    );
  }
  return (
    null,
    _collection(r, title, subtitle, r['thumbnailRenderer'], artists: artists),
  );
}

extension on String {
  String? get ifEmptyNull => isEmpty ? null : this;
}

// ----------------------------------------------------------------- pages

OnlineShelf _shelfOf(
  String title,
  List contents, {
  String? moreBrowseId,
  String? moreParams,
  String? renderer,
  int? itemsPerColumn,
}) {
  final songs = <OnlineSong>[];
  final cards = <OnlineCollection>[];
  for (final item in contents) {
    final list = _at(item, ['musicResponsiveListItemRenderer']);
    final two = _at(item, ['musicTwoRowItemRenderer']);
    final navButton = _at(item, ['musicNavigationButtonRenderer']);
    if (list is Map) {
      final row = list.cast<String, dynamic>();
      final s = songFromListItem(row);
      if (s != null) {
        songs.add(s);
      } else {
        final c = collectionFromListItem(row);
        if (c != null) cards.add(c);
      }
    } else if (two is Map) {
      final (s, c) = _twoRow(two.cast<String, dynamic>());
      if (s != null) songs.add(s);
      if (c != null) cards.add(c);
    } else if (navButton is Map) {
      final btn = navButton.cast<String, dynamic>();
      final btnTitle = runText(btn['buttonText']);
      if (btnTitle != null) {
        final browse =
            _at(btn, ['clickCommand', 'browseEndpoint']) ??
            _at(btn, ['navigationEndpoint', 'browseEndpoint']);
        final bId = browse is Map ? browse['browseId'] as String? ?? '' : '';
        cards.add(
          OnlineCollection(
            browseId: bId,
            title: btnTitle,
            kind: CollectionKind.playlist,
          ),
        );
      }
    }
  }
  return OnlineShelf(
    title,
    songs: songs,
    collections: cards,
    moreBrowseId: moreBrowseId,
    moreParams: moreParams,
    renderer: renderer,
    itemsPerColumn: itemsPerColumn,
  );
}

OnlineShelf _carousel(Map<String, dynamic> s, {String? rendererName}) {
  final header =
      _at(s, ['header', 'musicCarouselShelfBasicHeaderRenderer']) ??
      _at(s, ['header', 'musicImmersiveCarouselShelfBasicHeaderRenderer']);
  final more = _at(header, [
    'moreContentButton',
    'buttonRenderer',
    'navigationEndpoint',
    'browseEndpoint',
  ]);
  final contents = s['contents'] as List? ?? const [];
  final rawIpc = s['numItemsPerColumn'];
  final itemsPerColumn = rawIpc is int
      ? rawIpc
      : (rawIpc is String ? int.tryParse(rawIpc) : null);

  String? itemRenderer;
  if (contents.isNotEmpty) {
    final first = contents.first;
    if (first is Map) {
      if (first.containsKey('musicNavigationButtonRenderer')) {
        itemRenderer = 'musicNavigationButtonRenderer';
      } else if (first.containsKey('musicResponsiveListItemRenderer')) {
        itemRenderer = 'musicResponsiveListItemRenderer';
      }
    }
  }

  return _shelfOf(
    runText(_at(header, ['title'])) ?? '',
    contents,
    moreBrowseId: _at(more, ['browseId']) as String?,
    moreParams: _at(more, ['params']) as String?,
    renderer: itemRenderer ?? rendererName,
    itemsPerColumn: itemsPerColumn,
  );
}

/// Carousels (home, artist page), in page order. Empty shelves are dropped.
List<OnlineShelf> parseShelves(Map<String, dynamic> json) {
  final out = <OnlineShelf>[];
  void walk(Object? n) {
    if (n is Map) {
      for (final e in n.entries) {
        final v = e.value;
        if ((e.key == 'musicCarouselShelfRenderer' ||
                e.key == 'musicImmersiveCarouselShelfRenderer') &&
            v is Map) {
          out.add(_carousel(v.cast<String, dynamic>(), rendererName: e.key));
        } else {
          walk(v);
        }
      }
    } else if (n is List) {
      n.forEach(walk);
    }
  }

  walk(json);
  return out.where((s) => !s.isEmpty && s.title.isNotEmpty).toList();
}

/// Every song and card on a list page (library grids and shelves, a
/// playlist, a "More" page, or one of their continuation pages).
OnlineShelf parseListItems(Map<String, dynamic> json, String title) =>
    _shelfOf(title, [
      for (final k in const [
        'musicResponsiveListItemRenderer',
        'musicTwoRowItemRenderer',
      ])
        for (final r in findAll(json, k)) {k: r},
    ]);

/// The next-page token of a list page, new style first: on a playlist the
/// old-style token belongs to the "related" section, not the track list.
String? listContinuation(Map<String, dynamic> json) =>
    findAll(json, 'continuationCommand').firstOrNull?['token'] as String? ??
    homeContinuation(json);

/// A mood/genre chip on top of home: tapping it reloads home with [params].
class OnlineMood {
  const OnlineMood(this.title, this.params);
  final String title;
  final String params;

  Map<String, dynamic> toJson() => {'t': title, 'p': params};

  static OnlineMood? fromJson(Object? j) {
    if (j is! Map || j['t'] is! String || j['p'] is! String) return null;
    return OnlineMood(j['t'] as String, j['p'] as String);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OnlineMood &&
          runtimeType == other.runtimeType &&
          title == other.title &&
          params == other.params;

  @override
  int get hashCode => Object.hash(title, params);
}

List<OnlineMood> parseMoods(Map<String, dynamic> json) => [
  for (final c in findAll(json, 'chipCloudChipRenderer'))
    if ((
          runText(c['text']) ?? runText(c['chipText']),
          _at(c, ['navigationEndpoint', 'browseEndpoint']),
        )
        case (final String title, final Map browse)
        when browse['params'] is String)
      OnlineMood(title, browse['params'] as String),
];

/// Continuation token for more home sections.
String? homeContinuation(Map<String, dynamic> json) =>
    findAll(json, 'nextContinuationData').firstOrNull?['continuation']
        as String?;

/// Song search (Songs filter), page one or a continuation page.
(List<OnlineSong>, String?) parseSongSearch(Map<String, dynamic> json) {
  final shelf =
      _at(json, ['continuationContents', 'musicShelfContinuation']) as Map? ??
      findAll(json, 'musicShelfRenderer').firstOrNull;
  if (shelf == null) return (const <OnlineSong>[], null);
  final songs = [
    for (final c in (shelf['contents'] as List? ?? const []))
      if (_at(c, ['musicResponsiveListItemRenderer']) case final Map r)
        ?songFromListItem(r.cast<String, dynamic>()),
  ];
  final token =
      _at(shelf, ['continuations', 0, 'nextContinuationData', 'continuation'])
          as String?;
  return (songs, token);
}

/// One section of YouTube Music's unfiltered search page, in the order
/// YouTube returned it: the top-result card section first, then the flat
/// rows. Mochy's search shows these as they come — no re-ranking — so the
/// parser keeps YouTube's order and only splits rows into songs and
/// collections.
class OnlineSearchSection {
  const OnlineSearchSection({
    required this.title,
    this.songs = const [],
    this.collections = const [],
    this.isCard = false,
  });

  /// The shelf's title ("Top result" for the card section).
  final String title;

  /// The section's songs, in YouTube's order. In the card section the
  /// card's own song, when it is one, is first.
  final List<OnlineSong> songs;

  /// The section's artists, albums and playlists, in YouTube's order.
  final List<OnlineCollection> collections;

  /// True for the top-result card section.
  final bool isCard;
}

/// The unfiltered search page, as Mochy's searchSummary reads it: the
/// top-result card first, then the flat rows, all in YouTube's order
/// (Mochy: `YouTube.searchSummary`, one unfiltered `search` call, no
/// filter params, sections as returned). The rows after the card come in
/// `itemSectionRenderer` wrappers, not in kind shelves, so they are read
/// flat: a row with a video id is a song, a row with a browse id is a
/// collection, anything else (podcast episodes, channel profiles with no
/// kind) is dropped. Verified against the live "wiggle" answer
/// (2026-12-07): the card is The Wiggles, the first row Jason Derulo's
/// "Wiggle (con Snoop Dogg)", the parody third.
typedef OnlineSearchSummary = List<OnlineSearchSection>;

OnlineSearchSummary parseSearchSummary(Map<String, dynamic> json) {
  final sections = <OnlineSearchSection>[];

  OnlineSearchSection parseRows(
    String title, {
    required List<Object?> rows,
    OnlineSong? cardSong,
    OnlineCollection? cardCollection,
    bool isCard = false,
  }) {
    final songs = <OnlineSong>[if (cardSong != null) cardSong];
    final collections = <OnlineCollection>[
      if (cardCollection != null) cardCollection,
    ];
    final seenSongs = {for (final s in songs) s.videoId};
    final seenCols = {for (final c in collections) c.browseId};
    for (final item in rows) {
      final m = _at(item, ['musicResponsiveListItemRenderer']);
      if (m is! Map) continue;
      final row = m.cast<String, dynamic>();
      final song = songFromListItem(row);
      if (song != null && seenSongs.add(song.videoId)) {
        songs.add(song);
        continue;
      }
      final collection = collectionFromListItem(row);
      if (collection != null && seenCols.add(collection.browseId)) {
        collections.add(collection);
      }
    }
    return OnlineSearchSection(
      title: title,
      songs: songs,
      collections: collections,
      isCard: isCard,
    );
  }

  final card = findAll(json, 'musicCardShelfRenderer').firstOrNull;
  if (card != null) {
    final (song, collection) = _cardFromShelf(card);
    final title =
        runText(
          _at(card, [
            'header',
            'musicCardShelfHeaderBasicRenderer',
            'title',
          ]),
        ) ??
        runText(card['title']) ??
        'Top result';
    final section = parseRows(
      title,
      rows: (card['contents'] as List? ?? const []),
      cardSong: song,
      cardCollection: collection,
      isCard: true,
    );
    if (section.songs.isNotEmpty || section.collections.isNotEmpty) {
      sections.add(section);
    }
  }
  // The flat rows after the card: one itemSectionRenderer per row.
  final rows = <Object?>[];
  for (final s in findAll(json, 'itemSectionRenderer')) {
    rows.addAll(s['contents'] as List? ?? const []);
  }
  if (rows.isNotEmpty) {
    final section = parseRows('', rows: rows);
    if (section.songs.isNotEmpty || section.collections.isNotEmpty) {
      sections.add(section);
    }
  }
  return sections;
}

/// The "Top result" card of YouTube Music's unfiltered search: an artist,
/// album, playlist or song. (Prism's Parser.card.)
(OnlineSong?, OnlineCollection?) _cardFromShelf(Map<String, dynamic> r) {
  final titleRuns = _runs(r['title']);
  final title = runText(r['title']);
  if (title == null || title.isEmpty) return (null, null);
  final subtitleRuns = _runs(r['subtitle']);
  final subtitle = runText(r['subtitle']);
  final thumb = bestThumbnail(r['thumbnail']);
  final nav =
      _at(titleRuns.firstOrNull, ['navigationEndpoint']) ?? _at(r, ['onTap']);
  final watch = _at(nav, ['watchEndpoint']);
  if (watch is Map) {
    final videoId = watch['videoId'] as String?;
    if (videoId == null) return (null, null);
    final vt = _videoType(<String, dynamic>{
      'navigationEndpoint': <String, dynamic>{'watchEndpoint': watch},
    });
    if (vt == videoTypePodcast) return (null, null);
    int? duration;
    for (final run in subtitleRuns.reversed) {
      duration ??= parseDuration(run['text'] as String?);
    }
    final artists = _artistsFrom(subtitleRuns);
    final albumRun = subtitleRuns.where(_isAlbumRun).firstOrNull;
    final isVideo =
        vt == videoTypeOfficial || vt == videoTypeFanUpload;
    // A video card's views ("Video • Black Gryph0n & Baasik • 52M views
    // • 2:44"); a song card says none.
    final plays =
        isVideo && subtitle != null ? _countAfterArtist(subtitle, 2) : null;
    return (
      OnlineSong(
        videoId: videoId,
        title: title,
        artist: artists,
        album: albumRun?['text'] as String?,
        durationMs: duration,
        thumbnail: thumb,
        videoType: vt,
        plays: plays,
      ),
      null,
    );
  }
  final browse = _at(nav, ['browseEndpoint']);
  if (browse is! Map) return (null, null);
  final browseId = browse['browseId'] as String?;
  if (browseId == null) return (null, null);
  final kind = _kindFor(
    _at(browse, [
          'browseEndpointContextSupportedConfigs',
          'browseEndpointContextMusicConfig',
          'pageType',
        ])
        as String?,
    browseId,
  );
  if (kind == null) return (null, null);
  return (
    null,
    OnlineCollection(
      browseId: browseId,
      title: title,
      kind: kind,
      subtitle: subtitle,
      thumbnail: thumb,
    ),
  );
}

/// A view count in a subtitle ("Black Gryph0n & Baasik • 52M views •
/// 2:44"; a card's starts "Video • …"): the first segment with a number
/// after the [skip] leading ones (the type, the artist, whose name may
/// hold digits), not the length. Null when there's none.
int? _countAfterArtist(String subtitle, int skip) {
  final parts = subtitle.split(' • ').skip(skip).map((s) => s.trim());
  for (final p in parts) {
    if (p.contains(RegExp(r'\d')) && parseDuration(p) == null) {
      final n = countNumber(p);
      if (n > 0) return n;
    }
  }
  return null;
}

/// Album / artist / playlist rows from a filtered search.
List<OnlineCollection> parseCollectionSearch(Map<String, dynamic> json) => [
  for (final r in findAll(json, 'musicResponsiveListItemRenderer'))
    ?collectionFromListItem(r),
];

/// A filtered collection search page (one or a continuation) and its
/// next-page token, which sits where the Songs filter keeps it.
(List<OnlineCollection>, String?) parseCollectionSearchPage(
  Map<String, dynamic> json,
) {
  final shelf =
      _at(json, ['continuationContents', 'musicShelfContinuation']) as Map? ??
      findAll(json, 'musicShelfRenderer').firstOrNull;
  final token =
      _at(shelf, ['continuations', 0, 'nextContinuationData', 'continuation'])
          as String?;
  return (parseCollectionSearch(json), token);
}

/// Radio ("up next") rows from `next`. Podcast "episodes" (channel
/// reuploads) are dropped.
List<OnlineSong> parseRadio(Map<String, dynamic> json) {
  final out = <OnlineSong>[];
  for (final r in findAll(json, 'playlistPanelVideoRenderer')) {
    final song = _panelSong(r);
    if (song != null && song.videoType != videoTypePodcast) out.add(song);
  }
  return out;
}

/// The song `next` was asked about, with album and year when the response
/// states them (album tracks do; fan uploads name only a channel).
OnlineSong? parseSongDetails(Map<String, dynamic> json, String videoId) {
  for (final r in findAll(json, 'playlistPanelVideoRenderer')) {
    if (r['videoId'] == videoId) return _panelSong(r);
  }
  return null;
}

OnlineSong? _panelSong(Map<String, dynamic> r) {
  final id = r['videoId'] as String?;
  final title = runText(r['title']);
  if (id == null || title == null) return null;
  final byline = _runs(r['longBylineText']);
  // Before the first " • " is the credit; after it, views/likes/album/year.
  final cut = byline.indexWhere((x) => (x['text'] as String).trim() == '•');
  final credit = cut == -1 ? byline : byline.sublist(0, cut);
  final rest = cut == -1 ? const <Map<String, dynamic>>[] : byline.sublist(cut);
  final yearText = rest
      .map((x) => (x['text'] as String).trim())
      .where(_year.hasMatch)
      .firstOrNull;
  return OnlineSong(
    videoId: id,
    title: title,
    artist:
        _artistsFrom(credit) ?? credit.map((x) => x['text']).join().ifEmptyNull,
    album: byline.where(_isAlbumRun).firstOrNull?['text'] as String?,
    durationMs: parseDuration(runText(r['lengthText'])),
    thumbnail: bestThumbnail(r['thumbnail']),
    videoType: _videoType(r),
    year: yearText == null ? null : int.parse(yearText),
  );
}

/// Album, playlist or artist page.
OnlinePage parsePage(Map<String, dynamic> json) {
  final header =
      findAll(json, 'musicResponsiveHeaderRenderer').firstOrNull ??
      findAll(json, 'musicImmersiveHeaderRenderer').firstOrNull ??
      findAll(json, 'musicVisualHeaderRenderer').firstOrNull ??
      findAll(json, 'musicDetailHeaderRenderer').firstOrNull;
  final title = runText(header?['title']) ?? '';
  final thumb = bestThumbnail(header?['thumbnail']);
  final straplineArtist = runText(header?['straplineTextOne']);
  final isAlbum =
      findAll(json, 'musicResponsiveHeaderRenderer').isNotEmpty &&
      findAll(json, 'musicPlaylistShelfRenderer').isEmpty;

  final shelf =
      findAll(json, 'musicPlaylistShelfRenderer').firstOrNull ??
      findAll(json, 'musicShelfRenderer').firstOrNull;
  final songs = <OnlineSong>[];
  String? token;
  for (final c in (shelf?['contents'] as List? ?? const [])) {
    if (_at(c, ['musicResponsiveListItemRenderer']) case final Map r) {
      final s = songFromListItem(
        r.cast<String, dynamic>(),
        albumFallback: isAlbum ? title : null,
        thumbFallback: thumb,
        artistFallback: straplineArtist,
      );
      if (s != null) songs.add(s);
    }
    token ??=
        _at(c, [
              'continuationItemRenderer',
              'continuationEndpoint',
              'continuationCommand',
              'token',
            ])
            as String?;
  }
  token ??=
      _at(shelf, ['continuations', 0, 'nextContinuationData', 'continuation'])
          as String?;

  final bottomBrowse = _at(shelf, ['bottomEndpoint', 'browseEndpoint']);
  final moreSongsBrowseId = bottomBrowse is Map
      ? bottomBrowse['browseId'] as String?
      : null;
  final moreSongsParams = bottomBrowse is Map
      ? bottomBrowse['params'] as String?
      : null;

  return OnlinePage(
    title: title,
    // Artists have no subtitle; their audience line takes its place.
    subtitle:
        runText(header?['subtitle']) ??
        straplineArtist ??
        runText(header?['monthlyListenerCount']),
    thumbnail: thumb,
    songs: songs,
    shelves: parseShelves(json),
    continuation: token,
    moreSongsBrowseId: moreSongsBrowseId,
    moreSongsParams: moreSongsParams,
  );
}

/// More rows of a long playlist. Later pages answer in a different
/// container than page one (Koda scar: playlists stopped at 100 songs).
(List<OnlineSong>, String?) parsePageContinuation(
  Map<String, dynamic> json, {
  String? thumbFallback,
}) {
  final items =
      _at(json, [
            'onResponseReceivedActions',
            0,
            'appendContinuationItemsAction',
            'continuationItems',
          ])
          as List? ??
      _at(json, [
            'continuationContents',
            'musicPlaylistShelfContinuation',
            'contents',
          ])
          as List? ??
      const [];
  final songs = <OnlineSong>[];
  String? token;
  for (final c in items) {
    if (_at(c, ['musicResponsiveListItemRenderer']) case final Map r) {
      final s = songFromListItem(
        r.cast<String, dynamic>(),
        thumbFallback: thumbFallback,
      );
      if (s != null) songs.add(s);
    }
    token ??=
        _at(c, [
              'continuationItemRenderer',
              'continuationEndpoint',
              'continuationCommand',
              'token',
            ])
            as String?;
  }
  // Signed in, later pages can answer old style, token beside the rows.
  token ??=
      _at(json, [
            'continuationContents',
            'musicPlaylistShelfContinuation',
            'continuations',
            0,
            'nextContinuationData',
            'continuation',
          ])
          as String?;
  return (songs, token);
}

/// Query completions.
List<String> parseSuggestions(Map<String, dynamic> json) => [
  for (final s in findAll(json, 'searchSuggestionRenderer'))
    ?runText(s['suggestion']),
];

/// The signed-in name from `account/account_menu`, or null when YouTube
/// answered as signed out (no active account header).
String? parseAccountName(Map<String, dynamic> json) {
  final header = findAll(json, 'activeAccountHeaderRenderer').firstOrNull;
  return header == null ? null : runText(header['accountName']) ?? '';
}

/// The signed-in account's photo URL from `account/account_menu`, or null.
String? parseAccountPhoto(Map<String, dynamic> json) {
  final header = findAll(json, 'activeAccountHeaderRenderer').firstOrNull;
  return header == null ? null : bestThumbnail(header['accountPhoto']);
}

/// The lyrics tab's browse id from a `next` answer (`MPLY...`), or null
/// when YouTube has no lyrics for the song (the tab has no endpoint then).
String? parseLyricsBrowseId(Map<String, dynamic> json) {
  for (final tab in findAll(json, 'tabRenderer')) {
    final id = _at(tab, ['endpoint', 'browseEndpoint', 'browseId']);
    if (id is String && id.startsWith('MPLY')) return id;
  }
  return null;
}

/// Plain lyrics text from the lyrics tab's browse answer.
String? parseLyrics(Map<String, dynamic> json) => runText(
  findAll(json, 'musicDescriptionShelfRenderer').firstOrNull?['description'],
);

/// The other side of YouTube Music's Song / Video toggle in a `next`
/// answer: the music video of a song (or the song of a video), or null.
/// Searched by key, since the toggle's nesting moves between versions.
String? parseCounterpart(Object? json, String videoId) {
  String? firstVideoId(Object? node) {
    if (node is Map) {
      final id = node['videoId'];
      if (id is String && id != videoId) return id;
      for (final v in node.values) {
        final found = firstVideoId(v);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final v in node) {
        final found = firstVideoId(v);
        if (found != null) return found;
      }
    }
    return null;
  }

  bool mentions(Object? node) {
    if (node is Map) {
      if (node['videoId'] == videoId) return true;
      return node.values.any(mentions);
    }
    if (node is List) return node.any(mentions);
    return false;
  }

  // The queue lists many rows, each with its own toggle: only this song's.
  String? search(Object? node) {
    if (node is Map) {
      if (node['counterpart'] != null &&
          (!node.containsKey('primaryRenderer') ||
              mentions(node['primaryRenderer']))) {
        return firstVideoId(node['counterpart']);
      }
      for (final v in node.values) {
        final found = search(v);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final v in node) {
        final found = search(v);
        if (found != null) return found;
      }
    }
    return null;
  }

  return search(json);
}

