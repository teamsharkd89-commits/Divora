// The search ranking, ported from Prism's SearchRank (behaviour, not code:
// Prism is Kotlin, Divora is Dart; the scoring rules are the same).
//
// Prism's idea, in its own words: YouTube Music's own mixed search leans on
// whatever is trending, so Divora asks for songs, albums, artists,
// playlists separately and judges how well each matches what was typed.
// The single best match ("top result") is the highest-scoring item across
// the kinds, and songs of exactly the title typed are ordered by how often
// they have been played — the song most people mean is the one most people
// play. That is what puts "Wiggle (con Snoop Dogg)" by Jason Derulo above
// a parody called "Wiggle (bark fart)": both match the title, but only one
// has been played hundreds of millions of times.
//
// Pure functions over [OnlineSong]/[OnlineCollection] (no Isar, no network),
// so they are unit-testable on their own (see test/search_rank_test.dart).

import 'dart:math' as math;

import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/online/data/parsers.dart';

/// The kinds a ranked overview section can be, in the order the ranker
/// puts them (best-matching section first).
enum RankSection { songs, artists, albums, playlists }

/// One ranked search: the best match on top, each kind ranked, and the
/// order the overview shows the sections in. The top item is NOT removed
/// from its kind's list: the overview lifts it into the top card, the
/// full kind tabs keep it.
class RankedTopSearch {
  const RankedTopSearch({
    this.topSong,
    this.topCollection,
    this.songs = const [],
    this.artists = const [],
    this.albums = const [],
    this.playlists = const [],
    this.sectionOrder = const [
      RankSection.songs,
      RankSection.artists,
      RankSection.albums,
      RankSection.playlists,
    ],
  });

  /// The best match, when it is a song.
  final OnlineSong? topSong;

  /// The best match, when it is an artist, album or playlist.
  final OnlineCollection? topCollection;

  final List<OnlineSong> songs;
  final List<OnlineCollection> artists;
  final List<OnlineCollection> albums;
  final List<OnlineCollection> playlists;

  /// Non-empty sections, best-matching first.
  final List<RankSection> sectionOrder;

  bool get isEmpty =>
      topSong == null &&
      topCollection == null &&
      songs.isEmpty &&
      artists.isEmpty &&
      albums.isEmpty &&
      playlists.isEmpty;
}

// ---------------------------------------------------------------- normalise

/// Lower case, no accents or punctuation, "&" as "and", single spaces.
/// Accents are folded with a table for the Latin scripts Daniel searches
/// in (Spanish, English, French, Portuguese, German); anything else that
/// is a letter or a number is kept as-is.
String rankNorm(String s) {
  final lower = s.toLowerCase();
  final out = StringBuffer();
  var space = false;
  for (final rune in lower.runes) {
    final ch = String.fromCharCode(rune);
    if (ch == ' ') {
      space = true;
      continue;
    }
    if (ch == '&') {
      if (out.isNotEmpty) out.write(' ');
      out.write('and');
      space = true;
      continue;
    }
    final folded = _foldMap[ch] ?? ch;
    if (!_isWordText(folded)) continue; // punctuation/marks: no gap left
    if (space && out.isNotEmpty) out.write(' ');
    space = false;
    out.write(folded);
  }
  return out.toString();
}

bool _isWordText(String s) =>
    s.runes.every((r) => _wordRune.hasMatch(String.fromCharCode(r)));

final _wordRune = RegExp(r'\p{L}|\p{N}', unicode: true);

const _foldMap = <String, String>{
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a',
  'ă': 'a', 'ą': 'a', 'ǎ': 'a', 'ȁ': 'a', 'ȃ': 'a', 'ạ': 'a', 'ả': 'a',
  'ấ': 'a', 'ầ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a', 'ắ': 'a', 'ằ': 'a',
  'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a', 'æ': 'ae',
  'ç': 'c', 'ć': 'c', 'ĉ': 'c', 'ċ': 'c', 'č': 'c',
  'ð': 'd', 'ď': 'd', 'đ': 'd',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ĕ': 'e', 'ė': 'e',
  'ę': 'e', 'ě': 'e', 'ȅ': 'e', 'ȇ': 'e', 'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e',
  'ế': 'e', 'ề': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ĩ': 'i', 'ī': 'i', 'ĭ': 'i',
  'į': 'i', 'ı': 'i',
  'ł': 'l',
  'ñ': 'n', 'ń': 'n', 'ņ': 'n', 'ň': 'n', 'ŉ': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o',
  'ŏ': 'o', 'ő': 'o', 'ȍ': 'o', 'ȏ': 'o', 'ọ': 'o', 'ỏ': 'o', 'ố': 'o',
  'ồ': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o', 'ớ': 'o', 'ờ': 'o', 'ở': 'o',
  'ỡ': 'o', 'ợ': 'o', 'œ': 'oe',
  'ŕ': 'r', 'ŗ': 'r', 'ř': 'r',
  'ś': 's', 'ŝ': 's', 'ş': 's', 'š': 's', 'ș': 's',
  'ß': 'ss',
  'ţ': 't', 'ť': 't', 'ŧ': 't', 'ț': 't',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ũ': 'u', 'ū': 'u', 'ŭ': 'u',
  'ů': 'u', 'ű': 'u', 'ų': 'u', 'ȕ': 'u', 'ȗ': 'u', 'ụ': 'u', 'ủ': 'u',
  'ứ': 'u', 'ừ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
  'ý': 'y', 'ÿ': 'y', 'ŷ': 'y',
  'ž': 'z', 'ź': 'z', 'ż': 'z',
  'þ': 'th',
};

final _bracketed = RegExp(r'\s*[(\[].*?[)\]]');
final _dashTail = RegExp(r'\s+-\s+.*$');

/// "1989 (Taylor's Version)" and "Song - Remastered 2011" match "1989"
/// and "Song".
String coreTitle(String title) =>
    rankNorm(title.replaceAll(_bracketed, '').replaceAll(_dashTail, ''));

/// Words that make a version something other than the song: karaoke,
/// covers, sped-up edits, flips...
final _knockoff = RegExp(
  r'\b(instrumental|karaoke|cover|tribute|sped up|slowed|nightcore|8d|lofi|lo fi|piano version|made famous|flip|remix|mashup|bootleg)\b',
);

final _titleTails = RegExp(r'[(\\[]([^)\]]*)[)\]]|\s-\s(.*)$');

/// Such words in [title]'s brackets or " - …" tail that the query [q]
/// (normalised) doesn't ask for.
List<String> knockoffMarks(String title, String q) {
  final tails = _titleTails
      .allMatches(title)
      .map((m) => rankNorm(m.group(0)!))
      .join(' ');
  final asked = q.split(' ').toSet();
  return _knockoff
      .allMatches(tails)
      .map((m) => m.group(0)!)
      .where((m) => m.split(' ').any((w) => !asked.contains(w)))
      .toList();
}

/// "A Day To Remember" -> "adtr"; null for a single word (its initial is
/// no abbreviation).
String? _initialsOf(String name) {
  final words =
      coreTitle(name).split(' ').where((w) => w.isNotEmpty).toList();
  if (words.length < 2) return null;
  return words.map((w) => w[0]).join();
}

/// 0..1: how well [title] (with [extra], e.g. the artist) matches the
/// query.
double matchScore(String query, String title, String extra) {
  final q = rankNorm(query);
  if (q.isEmpty) return 0.0;
  final t = rankNorm(title);
  if (t == q) return 1.0;
  // "After Hours (Instrumental)" by a cover act isn't the After Hours
  // that was meant.
  if (coreTitle(title) == q) {
    return knockoffMarks(title, q).isNotEmpty ? 0.7 : 0.97;
  }
  final qWords = q.split(' ');
  final all = rankNorm('$title $extra').split(' ').toSet();
  // Title and artist typed together ("do i wanna know arctic monkeys").
  if (qWords.every((w) => all.contains(w)) &&
      coreTitle(title).split(' ').every((w) => qWords.contains(w))) {
    return 0.95;
  }
  // An abbreviation: "adtr" is A Day To Remember, "rhcp" Red Hot Chili
  // Peppers. Exact titles above still win (an artist really called "NF").
  if (_initialsOf(title) == q) return 0.9;
  if (t.startsWith(q)) return 0.75;
  if (qWords.every((w) => all.any((a) => a.startsWith(w)))) return 0.6;
  if (extra.isNotEmpty &&
      extra
          .split(RegExp(r' • |, | & '))
          .any((e) => _initialsOf(e) == q)) {
    return 0.55;
  }
  if (t.contains(q)) return 0.45;
  return 0.2;
}

// ------------------------------------------------------------------- scores

/// How strongly each kind of result answers an exact match.
double _weightSong(bool isVideo) => isVideo ? 0.72 : 0.86;

double _weightCollection(OnlineCollection c) => switch (c.kind) {
      CollectionKind.artist =>
        audienceOf(c.subtitle) >= 1000000 ? 1.0 : 0.8,
      CollectionKind.album =>
        (c.subtitle ?? '').startsWith('Single') ? 0.8 : 0.93,
      CollectionKind.playlist => 0.62,
    };

/// YouTube's own order within each kind stands in for popularity (a cover
/// album ranks below the original): each place down costs 0.08.
double _score(double match, double weight, int position) =>
    match * weight - position * 0.08;

/// A song or video of exactly the title typed, not a karaoke or cover
/// version of it.
bool _exactSong(String q, OnlineSong s) =>
    coreTitle(s.title) == q && knockoffMarks(s.title, q).isEmpty;

/// From this many plays, a song is one people mean when they type its
/// title.
const _knownSong = 1000000;

/// From this many, a hit: it outranks a card that doesn't even name it.
const _hitSong = 50000000;

/// A title several artists share ("upside down": Jack Johnson, Diana Ross,
/// a trending Hazbin Hotel song): those songs most played first, each
/// taking a place one of them held, the rest of the row as YouTube had it.
/// YouTube's own order leans on what's trending; the song most people mean
/// is the one most people play.
List<OnlineSong> byPlays(String q, List<OnlineSong> items) {
  final nq = rankNorm(q);
  final slots = <int>[];
  for (var i = 0; i < items.length; i++) {
    final s = items[i];
    if (_exactSong(nq, s) && s.plays != null) slots.add(i);
  }
  if (slots.length < 2) return items;
  final ordered = slots.map((i) => items[i]).toList()
    ..sort((a, b) => b.plays!.compareTo(a.plays!));
  final out = List<OnlineSong>.from(items);
  for (var k = 0; k < slots.length; k++) {
    out[slots[k]] = ordered[k];
  }
  return out;
}

/// Songs of exactly the title typed that YouTube's song search left out
/// but its unfiltered page shows join the songs, at the end ([byPlays]
/// then gives the most played the first place one of them holds).
/// "halo": the song search had a Halo game soundtrack and LP's live Halo,
/// the page Beyoncé's Halo (2.7B plays).
List<OnlineSong> _withPageSongs(
  String q,
  List<OnlineSong> songs,
  List<OnlineSong> page,
) {
  final extra = page
      .where(
        (s) =>
            _exactSong(q, s) &&
            (s.plays ?? 0) >= _knownSong &&
            songs.every((r) => r.videoId != s.videoId),
      )
      .toList();
  final seen = <String>{};
  final deduped = extra.where((s) => seen.add(s.videoId)).toList();
  if (deduped.isEmpty) return songs;
  return [...songs, ...deduped];
}

/// Whether YouTube's card stands against [hit], the most played song of
/// exactly the title typed. A song card holds when it's that song's
/// artist, or played nearly as often; a card of another kind when it
/// names exactly what was typed, or [hit] isn't a hit.
bool _cardHolds(
  String q,
  _RankCard card,
  int? cardPlays,
  OnlineSong? hit,
) {
  if (hit == null || (hit.plays ?? 0) < _knownSong) return true;
  if (card.isSong) {
    final hitArtist = rankNorm(hit.artist ?? '');
    if (hitArtist.isNotEmpty &&
        card.artistNames.any((a) => a == hitArtist)) {
      return true;
    }
    return (cardPlays ?? 0) * 3 >= (hit.plays ?? 0) * 2;
  }
  if (_yieldsToHit(card, hit)) return false;
  return matchScore(q, card.title, card.subtitle) >= 0.97 ||
      (hit.plays ?? 0) < _hitSong;
}

/// From this many plays, a song outranks another artist's soundtrack,
/// cover or tribute collection of its title.
const _collectionHit = 20000000;

/// From this many plays, it outranks another artist's album of its title
/// that came out this year or last ("africa" → a 2026 album by someone
/// new, against Toto's Africa). Not an older one, however big the song.
const _bigHit = 100000000;

/// Collections of other people's songs: a film's soundtrack, a cast
/// recording, covers, a tribute, karaoke.
final _collectionWords = RegExp(
  r'\b(soundtrack|ost|music from|original cast|cast recording|tribute|covers?|karaoke|made famous|instrumental)\b',
);

/// Another artist's album or playlist of the title that gives way to
/// [hit]: a collection of other people's songs, or a new album against a
/// big song. The hit's own album stands.
bool _yieldsToHit(_RankCard card, OnlineSong hit) {
  if (!card.isCollection) return false;
  final plays = hit.plays;
  if (plays == null) return false;
  final artist = rankNorm(hit.artist ?? '');
  if (artist.isNotEmpty &&
      (card.subtitle.split(' • ').any((s) => rankNorm(s) == artist))) {
    return false;
  }
  final isAlbum = card.section == RankSection.albums;
  return (plays >= _bigHit && isAlbum && _isNewCollection(card)) ||
      (plays >= _collectionHit &&
          _collectionWords.hasMatch(
            rankNorm('${card.title} ${card.subtitle}'),
          ));
}

bool _isNewCollection(_RankCard card) {
  final parts = card.subtitle.split(' • ');
  final year = parts.reversed
      .firstWhere(
        (p) => RegExp(r'^\d{4}$').hasMatch(p.trim()),
        orElse: () => '',
      )
      .trim();
  if (year.isEmpty) return false;
  return int.parse(year) >= DateTime.now().year - 1;
}

/// An artist only called what was typed doesn't take the top from a song
/// far better known ("roar": the artist ROAR, 12M a month, against Katy
/// Perry's Roar, played billions of times). Monthly listeners against
/// all-time plays, so the song has to be played 30x the artist's audience.
const _songOverArtist = 30;

/// How strongly YouTube's own "Top result" card counts: above a near
/// match or a literal title from someone unknown; a match from an artist
/// the listener plays can still climb past it. (No taste in Divora yet,
/// so the card's only challenger is the most-played song.)
const _cardPrior = 0.95;

/// YouTube's card, signed out, is sometimes a knock-off ("after hours" →
/// an instrumental cover, "blinding lights" → a reggae flip): a version
/// the query didn't ask for gets no head start.
bool _trustCard(String query, _RankCard card) =>
    knockoffMarks(card.title, rankNorm(query)).isEmpty;

/// The card, normalised for ranking: what it is, where it belongs, how
/// often it has been played.
class _RankCard {
  const _RankCard({
    required this.title,
    required this.subtitle,
    required this.section,
    required this.isSong,
    required this.isVideo,
    this.plays,
    this.artistNames = const [],
    this.isCollection = false,
  });

  final String title;
  final String subtitle;
  final RankSection section;
  final bool isSong;
  final bool isVideo;
  final int? plays;

  /// Normalised artist names, for a song card.
  final List<String> artistNames;

  /// True for an artist/album/playlist card.
  final bool isCollection;
}

_RankCard? _cardOf({
  OnlineSong? song,
  OnlineCollection? collection,
}) {
  if (song != null) {
    return _RankCard(
      title: song.title,
      subtitle: song.artist ?? '',
      section: RankSection.songs,
      isSong: true,
      isVideo: song.isVideo,
      plays: song.plays,
      artistNames: _splitArtists(song.artist),
    );
  }
  if (collection != null) {
    final section = switch (collection.kind) {
      CollectionKind.artist => RankSection.artists,
      CollectionKind.album => RankSection.albums,
      CollectionKind.playlist => RankSection.playlists,
    };
    return _RankCard(
      title: collection.title,
      subtitle: collection.subtitle ?? '',
      section: section,
      isSong: false,
      isVideo: false,
      isCollection: true,
    );
  }
  return null;
}

List<String> _splitArtists(String? artist) {
  if (artist == null || artist.isEmpty) return const [];
  return artist
      .split(RegExp(r', | & | • '))
      .map((a) => rankNorm(a.trim()))
      .where((a) => a.isNotEmpty)
      .toList();
}

/// Ranks the per-kind searches the way Prism does: the card first when
/// it holds, songs of the title ordered by plays, every item scored by
/// how well it matches and YouTube's order within its kind, the top
/// result the best-scoring item across the kinds, sections best-matching
/// first. No taste yet: Divora's taste profile is not wired here, so
/// familiarity is always zero and never moves a result.
RankedTopSearch rankTopSearch({
  required String query,
  required List<OnlineSong> songs,
  required List<OnlineCollection> artists,
  required List<OnlineCollection> albums,
  required List<OnlineCollection> playlists,
  OnlineSong? cardSong,
  OnlineCollection? cardCollection,
  List<OnlineSong> pageSongs = const [],
}) {
  final q = rankNorm(query);
  var songList = _withPageSongs(q, songs, pageSongs);
  songList = byPlays(q, songList);

  // The most played song of exactly this title, as YouTube's song
  // search shows them.
  OnlineSong? hit;
  for (final s in songList) {
    if (_exactSong(q, s) && s.plays != null) {
      if (hit == null || s.plays! > hit.plays!) hit = s;
    }
  }

  // YouTube's card also leads its own kind's row (its per-kind search
  // sometimes leaves it out, or low down). A music video as the card
  // gives way to the song itself when the song results have it.
  _RankCard? card = _cardOf(song: cardSong, collection: cardCollection);
  OnlineSong? asSong;
  if (cardSong != null && cardSong.isVideo) {
    final by = _splitArtists(cardSong.artist).toSet();
    asSong = songList.where((s) => !s.isVideo).firstWhere(
          (s) =>
              coreTitle(s.title) == coreTitle(cardSong.title) &&
              _splitArtists(s.artist).any(by.contains),
          orElse: () => cardSong,
        );
    if (asSong != cardSong) {
      card = _RankCard(
        title: asSong.title,
        subtitle: asSong.artist ?? '',
        section: RankSection.songs,
        isSong: true,
        isVideo: false,
        plays: asSong.plays,
        artistNames: _splitArtists(asSong.artist),
      );
    }
  }
  final cardPlays = card == null
      ? null
      : (card.isSong
          ? (songList
                  .where((s) => s.videoId == cardSong?.videoId)
                  .firstOrNull
                  ?.plays ??
              card.plays)
          : null);
  final trusted = card != null &&
      _trustCard(query, card) &&
      _cardHolds(q, card, cardPlays, hit)
      ? card
      : null;

  // The card sits first in its row; songs are ordered by plays.
  List<OnlineSong> rankedSongs = songList;
  List<OnlineCollection> rankedArtists = artists;
  List<OnlineCollection> rankedAlbums = albums;
  List<OnlineCollection> rankedPlaylists = playlists;
  if (trusted != null) {
    switch (trusted.section) {
      case RankSection.songs:
        // The video card was replaced by its song above, so look the song
        // up by its own id, not the video's.
        final id = asSong?.videoId ?? cardSong?.videoId;
        final item = id == null
            ? null
            : songList.where((s) => s.videoId == id).firstOrNull;
        if (item != null) {
          rankedSongs = [
            item,
            ...songList.where((s) => s.videoId != id),
          ];
        } else if (cardSong != null) {
          rankedSongs = [asSong ?? cardSong, ...songList];
        }
      case RankSection.artists:
        final id = cardCollection?.browseId;
        rankedArtists = _withCardFirst(rankedArtists, id, cardCollection);
      case RankSection.albums:
        final id = cardCollection?.browseId;
        rankedAlbums = _withCardFirst(rankedAlbums, id, cardCollection);
      case RankSection.playlists:
        final id = cardCollection?.browseId;
        rankedPlaylists = _withCardFirst(rankedPlaylists, id, cardCollection);
    }
  }

  // Score every item: the card as YouTube's first, at least at the prior.
  double songScore(OnlineSong s, int i) {
    final base = _score(
      matchScore(query, s.title, s.artist ?? ''),
      _weightSong(s.isVideo),
      i,
    );
    if (trusted != null &&
        trusted.section == RankSection.songs &&
        (s.videoId == cardSong?.videoId ||
            s.videoId == asSong?.videoId)) {
      return math.max(
        _score(
          matchScore(query, s.title, s.artist ?? ''),
          _weightSong(s.isVideo),
          0,
        ),
        _cardPrior,
      );
    }
    return base;
  }

  double collectionScore(OnlineCollection c, int i) {
    final base = _score(
      matchScore(query, c.title, c.subtitle ?? ''),
      _weightCollection(c),
      i,
    );
    if (trusted != null && c.browseId == cardCollection?.browseId) {
      return math.max(
        _score(
          matchScore(query, c.title, c.subtitle ?? ''),
          _weightCollection(c),
          0,
        ),
        _cardPrior,
      );
    }
    return base;
  }

  final songScores = [
    for (var i = 0; i < rankedSongs.length; i++) songScore(rankedSongs[i], i),
  ];
  final artistScores = [
    for (var i = 0; i < rankedArtists.length; i++)
      collectionScore(rankedArtists[i], i),
  ];
  final albumScores = [
    for (var i = 0; i < rankedAlbums.length; i++)
      collectionScore(rankedAlbums[i], i),
  ];
  final playlistScores = [
    for (var i = 0; i < rankedPlaylists.length; i++)
      collectionScore(rankedPlaylists[i], i),
  ];

  // The top result: the best score among the first three of each kind.
  double bestOf(List<double> scores) =>
      scores.take(3).fold(0.0, (a, b) => a > b ? a : b);
  final candidates = <({double score, Object item})>[];
  for (var i = 0; i < rankedSongs.length && i < 3; i++) {
    candidates.add((score: songScores[i], item: rankedSongs[i]));
  }
  for (var i = 0; i < rankedArtists.length && i < 3; i++) {
    candidates.add((score: artistScores[i], item: rankedArtists[i]));
  }
  for (var i = 0; i < rankedAlbums.length && i < 3; i++) {
    candidates.add((score: albumScores[i], item: rankedAlbums[i]));
  }
  for (var i = 0; i < rankedPlaylists.length && i < 3; i++) {
    candidates.add((score: playlistScores[i], item: rankedPlaylists[i]));
  }
  Object? top;
  double topScore = 0.0;
  for (final c in candidates) {
    if (top == null || c.score > topScore) {
      top = c.item;
      topScore = c.score;
    }
  }

  // An artist only called what was typed doesn't take the top from a
  // song far better known.
  if (top is OnlineCollection &&
      top.kind == CollectionKind.artist &&
      rankNorm(top.title) == q) {
    final audience = audienceOf(top.subtitle);
    if (audience > 0 &&
        hit != null &&
        (hit.plays ?? 0) >= _songOverArtist * audience) {
      top = hit;
    }
  }
  // Nor does another artist's album or playlist of the title, scored on
  // its own, against a far bigger song.
  if (hit != null && top is OnlineCollection) {
    final cardForTop = _RankCard(
      title: top.title,
      subtitle: top.subtitle ?? '',
      section: top.kind == CollectionKind.album
          ? RankSection.albums
          : RankSection.playlists,
      isSong: false,
      isVideo: false,
      isCollection: true,
    );
    if (_yieldsToHit(cardForTop, hit)) top = hit;
  }
  // A title track ("After Hours" by The Weeknd) gives way to the album
  // it names.
  if (top is OnlineSong) {
    // A local copy: `top` is captured by the closure below, which loses
    // its promoted type.
    final topSong = top;
    final album = rankedAlbums.where((a) {
      if (a.kind != CollectionKind.album) return false;
      if ((a.subtitle ?? '').startsWith('Single')) return false;
      final artist = topSong.artist ?? '';
      return coreTitle(a.title) == coreTitle(topSong.title) &&
          coreTitle(a.title) == q &&
          artist.isNotEmpty &&
          (a.subtitle ?? '')
              .toLowerCase()
              .contains(artist.toLowerCase());
    }).firstOrNull;
    if (album != null) top = album;
  }

  // Sections, best-matching first: ranked by what's left once the top
  // result is lifted out of its row.
  final topArtist =
      top is OnlineCollection && top.kind == CollectionKind.artist
          ? rankNorm(top.title)
          : null;
  bool byTopArtist(Object item) {
    if (topArtist == null) return false;
    if (item is OnlineSong) {
      return _splitArtists(item.artist).contains(topArtist);
    }
    if (item is OnlineCollection) {
      return (item.subtitle ?? '')
          .split(' • ')
          .any((s) => rankNorm(s) == topArtist);
    }
    return false;
  }

  double sectionBest(
    List<Object> items,
    List<double> scores,
    RankSection section,
  ) {
    var best = 0.0;
    for (var i = 0; i < items.length; i++) {
      if (items[i] != top && scores[i] > best) best = scores[i];
    }
    final related =
        items.any(byTopArtist) ? 0.8 : 0.0;
    final floor = section == RankSection.songs ? 0.5 : 0.0;
    return best > related
        ? (best > floor ? best : floor)
        : (related > floor ? related : floor);
  }

  final order = <({RankSection section, double best})>[
    (
      section: RankSection.songs,
      best: sectionBest(rankedSongs, songScores, RankSection.songs),
    ),
    (
      section: RankSection.artists,
      best: sectionBest(rankedArtists, artistScores, RankSection.artists),
    ),
    (
      section: RankSection.albums,
      best: sectionBest(rankedAlbums, albumScores, RankSection.albums),
    ),
    (
      section: RankSection.playlists,
      best: sectionBest(rankedPlaylists, playlistScores, RankSection.playlists),
    ),
  ]..sort((a, b) => b.best.compareTo(a.best));
  final sectionOrder = [
    for (final e in order)
      if (_sectionItems(e.section, rankedSongs, rankedArtists, rankedAlbums,
              rankedPlaylists)
          .isNotEmpty)
        e.section,
  ];

  return RankedTopSearch(
    topSong: top is OnlineSong ? top : null,
    topCollection: top is OnlineCollection ? top : null,
    songs: rankedSongs,
    artists: rankedArtists,
    albums: rankedAlbums,
    playlists: rankedPlaylists,
    sectionOrder: sectionOrder.isEmpty
        ? const [
            RankSection.songs,
            RankSection.artists,
            RankSection.albums,
            RankSection.playlists,
          ]
        : sectionOrder,
  );
}

List<Object> _sectionItems(
  RankSection section,
  List<OnlineSong> songs,
  List<OnlineCollection> artists,
  List<OnlineCollection> albums,
  List<OnlineCollection> playlists,
) =>
    switch (section) {
      RankSection.songs => songs,
      RankSection.artists => artists,
      RankSection.albums => albums,
      RankSection.playlists => playlists,
    };

List<OnlineCollection> _withCardFirst(
  List<OnlineCollection> items,
  String? id,
  OnlineCollection? card,
) {
  if (card == null) return items;
  return [card, ...items.where((c) => c.browseId != id)];
}

// --------------------------------------------------------------------- merge

/// Merges the ranked online songs ([ranked], page one in rank order) with
/// the continuation pages ([extra]) and the local library matches
/// ([local], Isar rows) into the one list the search shows: the ranked
/// order stands, a song already in the library keeps its local row — the
/// downloaded/owned copy — at YouTube's rank, and local-only matches come
/// after the online ones.
List<Song> mergeRankedSongs({
  required List<OnlineSong> ranked,
  required List<OnlineSong> extra,
  required List<Song> local,
}) {
  Song rowFor(OnlineSong o) =>
      local.where((s) => s.path == o.path).firstOrNull ?? o.toSong();
  final out = <Song>[for (final o in ranked) rowFor(o)];
  final seen = {for (final s in out) s.path};
  for (final o in extra) {
    if (seen.add(o.path)) out.add(rowFor(o));
  }
  for (final s in local) {
    if (seen.add(s.path)) out.add(s);
  }
  return out;
}
