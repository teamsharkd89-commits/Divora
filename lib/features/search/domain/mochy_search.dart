// Mochy's search, in Dart: the app shows YouTube Music's own order, and
// the top-result card is Mochy's one small rule on top of it (see
// OnlineSearchResult.kt: pickTopResult / matchScore / searchWords in
// realidkroo/Mochy-Music, and YouTube.searchSummary in z-huang/InnerTune,
// the library Mochy's pack is built on). No scores, no re-ranking of the
// lists, no plays ordering: the lists stay exactly as YouTube Music
// returns them. The top pick is YouTube's own first item unless another
// result matches the typed words clearly better.
//
// Ported behaviour, not code: Mochy is Kotlin, Divora is Dart; the rules
// are the same. Pure functions over [OnlineSong]/[OnlineCollection] (no
// Isar, no network), so they are unit-testable on their own (see
// test/mochy_search_test.dart).

import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/online/data/parsers.dart';

/// The kinds an overview section can be, in the order the summary puts
/// them (the order YouTube Music returned its rows).
enum RankSection { songs, artists, albums, playlists }

/// One item the top-result pick can choose: a song or a collection, with
/// the title and credits Mochy's rule scores.
class MochyTopItem {
  const MochyTopItem({
    required this.title,
    required this.credits,
    required this.item,
    this.isVideoSong = false,
    this.isArtist = false,
  });

  /// The title as YouTube shows it.
  final String title;

  /// The credits the title is matched with: the song's artists, the
  /// album's artists, the playlist's author; artists carry none.
  final String credits;

  /// The picked result: an [OnlineSong] or an [OnlineCollection].
  final Object item;

  /// A music video rather than the song itself: it gives way a little.
  final bool isVideoSong;

  /// An artist: an exact name match takes the top at once.
  final bool isArtist;
}

// -------------------------------------------------------------------- words

/// Lowercase, no accents or punctuation, "&" as "and", single spaces.
/// Accents are folded with a table for the Latin scripts Daniel searches
/// in (Spanish, English, French, Portuguese, German); anything else that
/// is a letter or a number is kept as-is. Mochy does this with NFD
/// normalisation (strip the combining marks); Dart has none, so the table
/// below is the equivalent for these scripts.
String mochyNorm(String s) {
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

/// Lowercase words without accents, so "Beyoncé" and "beyonce" match
/// (Mochy's searchWords).
List<String> searchWords(String text) => mochyNorm(
  text,
).split(' ').where((w) => w.isNotEmpty).toList();

// --------------------------------------------------------------- top result

/// How well an item's title and credits cover the typed words: all of
/// them beats some, the exact title beats both, and a music video gives
/// way to the song (Mochy's matchScore).
int matchScore(MochyTopItem item, List<String> words, String typed) {
  final title = searchWords(item.title);
  final credits = searchWords(item.credits);
  final known = {...title, ...credits};
  final found = words.where(known.contains).length;
  if (found == 0) return 0;
  var score = found * 100 ~/ words.length;
  if (title.join(' ') == typed) {
    score += 100;
  } else if (found == words.length) {
    score += 40;
  }
  if (item.isVideoSong) score -= 5;
  return score < 1 ? 1 : score;
}

/// YouTube's own first pick, unless another result matches the typed
/// words clearly better; taking the first song anywhere showed songs
/// nobody searched for (Mochy's pickTopResult).
MochyTopItem? pickTopResult(List<MochyTopItem> items, String query) {
  if (items.isEmpty) return null;
  final words = searchWords(query);
  if (words.isEmpty) return items.first;
  final typed = words.join(' ');
  // An artist only called what was typed takes the top at once.
  for (final item in items) {
    if (item.isArtist && searchWords(item.title).join(' ') == typed) {
      return item;
    }
  }
  // The highest score wins, and on a tie the one YouTube put first.
  MochyTopItem? best;
  var bestScore = 0;
  for (final item in items) {
    final score = matchScore(item, words, typed);
    if (score > bestScore) {
      best = item;
      bestScore = score;
    }
  }
  return best ?? items.first;
}

/// The summary's items, flat, in YouTube's order: each section's songs
/// then its collections (the card section's card first, as the parser
/// puts it). The top pick scores these.
List<MochyTopItem> flattenSummary(OnlineSearchSummary summary) {
  final out = <MochyTopItem>[];
  for (final sec in summary) {
    for (final s in sec.songs) {
      out.add(
        MochyTopItem(
          title: s.title,
          credits: s.artist ?? '',
          item: s,
          isVideoSong: s.isVideo,
        ),
      );
    }
    for (final c in sec.collections) {
      out.add(
        MochyTopItem(
          title: c.title,
          // An artist carries no credits in Mochy's rule; an album or a
          // playlist carries its subtitle (artist, author, year...).
          credits: c.kind == CollectionKind.artist
              ? ''
              : (c.subtitle ?? ''),
          item: c,
          isArtist: c.kind == CollectionKind.artist,
        ),
      );
    }
  }
  return out;
}

// -------------------------------------------------------------------- merge

/// Merges the online songs ([online], YouTube's order, never re-ranked)
/// with the local library matches ([local], Isar rows) into the one list
/// the search shows: the online order stands, a song already in the
/// library keeps its local row — the downloaded/owned copy — at YouTube's
/// place, and local-only matches come after the online ones. Local and
/// online are never scored against each other: that is what kept burying
/// the hit.
List<Song> mergeSummarySongs({
  required List<OnlineSong> online,
  required List<Song> local,
}) {
  Song rowFor(OnlineSong o) =>
      local.where((s) => s.path == o.path).firstOrNull ?? o.toSong();
  final out = <Song>[for (final o in online) rowFor(o)];
  final seen = {for (final s in out) s.path};
  for (final s in local) {
    if (seen.add(s.path)) out.add(s);
  }
  return out;
}

/// The overview's section order, from the summary: the kinds in the order
/// their rows appear in YouTube's answer, then any other kind that has
/// content, in the default order. Mochy shows the summary's sections as
/// they come; Divora's overview needs the fixed kinds, so the summary
/// only orders them.
List<RankSection> sectionOrderFromSummary(
  OnlineSearchSummary summary,
  Set<RankSection> withContent,
) {
  final order = <RankSection>[];
  void add(RankSection kind) {
    if (withContent.contains(kind) && !order.contains(kind)) {
      order.add(kind);
    }
  }

  for (final sec in summary) {
    if (sec.songs.isNotEmpty) add(RankSection.songs);
    for (final c in sec.collections) {
      add(
        switch (c.kind) {
          CollectionKind.artist => RankSection.artists,
          CollectionKind.album => RankSection.albums,
          CollectionKind.playlist => RankSection.playlists,
        },
      );
    }
  }
  for (final kind in RankSection.values) {
    add(kind);
  }
  return order;
}
