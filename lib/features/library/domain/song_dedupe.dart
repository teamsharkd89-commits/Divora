import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/search/domain/artist_credits.dart';

/// One row per track.
///
/// WHY THIS EXISTS — the duplicate on artist (and album) pages, traced:
/// playing a song online persists a `yt:<videoId>` [Song] row in Isar
/// (PlaybackNotifier writes the playing song into the database on every
/// load), and downloading that same song inserts a SECOND row with the
/// downloaded file's path (DownloadsNotifier._executeDownload). Both rows
/// carry the same title/artist/album, so a raw library query —
/// ArtistCatalog.songsFor, songsForAlbum, the Songs list with "Show cached
/// songs" on — returns both and the page shows the song twice: the `yt:`
/// row with the downloaded check (its videoId is in downloaded_video_ids)
/// and the file row without it (a file path has no videoId).
///
/// [dedupeSongs] collapses those two rows into one, keeping the local file
/// row: tapping it plays the downloaded file directly, offline, with no
/// setting in the way. The downloaded check stays visible because SongTile
/// also treats a file inside a download folder as downloaded
/// (DownloadFolders.contains). Two genuinely different songs are never
/// merged: they must share the cleaned title AND a credited artist AND
/// (when both are known) the album and a duration within 3 seconds — the
/// same twin rule OnlinePlayback.localTwin already uses to play a local
/// file for an online song.
List<Song> dedupeSongs(List<Song> songs) {
  if (songs.length < 2) return songs;
  // Candidates by cleaned title: a title bucket stays tiny, so the
  // pairwise checks below stay cheap even for the whole Songs list.
  final byTitle = <String, List<Song>>{};
  final kept = <Song>[];
  for (final song in songs) {
    final bucket = byTitle.putIfAbsent(_cleanTitle(song.title), () => []);
    var twinIndex = -1;
    for (var i = 0; i < bucket.length; i++) {
      if (_sameTrack(bucket[i], song)) {
        twinIndex = i;
        break;
      }
    }
    if (twinIndex < 0) {
      bucket.add(song);
      kept.add(song);
      continue;
    }
    final keptTwin = bucket[twinIndex];
    // The file row wins over the online row: it plays offline.
    if (keptTwin.isRemote && !song.isRemote) {
      bucket[twinIndex] = song;
      kept[kept.indexOf(keptTwin)] = song;
    }
    // Otherwise the first row stands: a file row already kept over an
    // online twin, or two identical file rows where the first is as good
    // as the second.
  }
  return kept;
}

bool _sameTrack(Song a, Song b) {
  // Two online rows are the same track only when they are the same video:
  // a different videoId is a different row, even for the same song.
  if (a.isRemote && b.isRemote) return a.path == b.path;
  if (_cleanTitle(a.title) != _cleanTitle(b.title)) return false;
  // A shared credited artist, whole names only (so "Drake" never claims a
  // song by "Drakeo the Ruler").
  final aArtists = creditedArtists(a).map((n) => n.toLowerCase()).toSet();
  final bArtists = creditedArtists(b).map((n) => n.toLowerCase()).toSet();
  if (aArtists.intersection(bArtists).isEmpty) return false;
  // Same album when both songs name one; a missing album never blocks.
  final aAlbum = _cleanAlbum(a.album);
  final bAlbum = _cleanAlbum(b.album);
  if (aAlbum.isNotEmpty && bAlbum.isNotEmpty && aAlbum != bAlbum) {
    return false;
  }
  // Duration within 3 seconds when both are known (localTwin's rule).
  final aDur = a.duration;
  final bDur = b.duration;
  if (aDur != null && bDur != null && (aDur - bDur).abs() > 3000) {
    return false;
  }
  return true;
}

// Same cleaning OnlinePlayback.normalizeTitle uses for its local twin:
// bracketed tags (official/lyrics/audio/video/visualizer/remaster/feat…)
// and a trailing feat. credit are noise, not part of the title.
final _decoration = RegExp(
  r'[\(\[][^\)\]]*\b(official|lyrics?|audio|video|visuali[sz]er|remaster(ed)?|feat\.?|ft\.?|with)\b[^\)\]]*[\)\]]',
  caseSensitive: false,
);
final _trailingFeat = RegExp(
  r'\s+(feat\.?|ft\.?|featuring)\s.*$',
  caseSensitive: false,
);
final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

String _cleanTitle(String t) => t
    .replaceAll(_decoration, ' ')
    .replaceAll(_trailingFeat, '')
    .toLowerCase()
    .replaceAll(_nonWord, ' ')
    .trim();

String _cleanAlbum(String? album) =>
    (album ?? '').toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

/// The grouping key for an album on the artist page. The raw tag is too
/// fragile: the same record shows up as "No Hay Ángeles Aquí", "No Hay
/// Angeles Aqui" (no accents) or "Alaska (Single)" vs "Alaska", and the
/// page would split it into two album groups with the same songs in both.
/// Accents, punctuation and edition tags in parentheses (single, EP,
/// deluxe, remaster…) are noise for grouping — "En Vivo" and other
/// meaningful tags are kept, so a live album still groups apart.
String normalizeAlbumKey(String? album) {
  var s = (album ?? '').trim().toLowerCase();
  if (s.isEmpty) return '';
  s = s.replaceAll(_editionParen, '');
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    buf.write(_diacritics[ch] ?? ch);
  }
  return buf.toString().replaceAll(RegExp(r'[^a-z0-9]+'), '');
}

final _editionParen = RegExp(
  r'\([^)]*\b(single|ep|deluxe|expanded|remaster(ed)?|anniversary|edition|explicit|clean)\b[^)]*\)',
  caseSensitive: false,
);

const _diacritics = <String, String>{
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a',
  'ā': 'a', 'ă': 'a', 'ą': 'a',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ĕ': 'e',
  'ė': 'e', 'ę': 'e', 'ě': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ĩ': 'i', 'ī': 'i',
  'ĭ': 'i', 'į': 'i', 'ı': 'i',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o',
  'ō': 'o', 'ŏ': 'o', 'ő': 'o',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ũ': 'u', 'ū': 'u',
  'ŭ': 'u', 'ů': 'u', 'ű': 'u', 'ų': 'u',
  'ý': 'y', 'ÿ': 'y', 'ñ': 'n', 'ç': 'c', 'ß': 'ss', 'æ': 'ae', 'œ': 'oe',
};

/// One row per song for Home's "Para ti" — the same track from different
/// uploads (different videoIds, different shelves) is one song: keep the
/// first (best-ranked) copy. Rule: same cleaned title + a shared credited
/// artist + duration within 3 s when both are known, the same rule the
/// artist page uses ([_sameSongIgnoringAlbum]). Genuinely different
/// versions survive because their titles differ ("(Live)", "(Acoustic)"
/// are not stripped by [_cleanTitle]) or their durations differ clearly.
List<Song> dedupeSameSongs(List<Song> songs) {
  if (songs.length < 2) return songs;
  final byTitle = <String, List<Song>>{};
  final kept = <Song>[];
  for (final song in songs) {
    final bucket = byTitle.putIfAbsent(_cleanTitle(song.title), () => []);
    var twin = false;
    for (final other in bucket) {
      if (_sameSongIgnoringAlbum(other, song)) {
        twin = true;
        break;
      }
    }
    if (!twin) {
      bucket.add(song);
      kept.add(song);
    }
  }
  return kept;
}

/// One row per song on an ARTIST page — the display dedupe, on top of
/// [dedupeSongs].
///
/// WHY: [dedupeSongs] deliberately keeps two rows when their album differs,
/// because in the Songs list they may be different versions. On one artist
/// page that is exactly the duplicate Daniel sees: the same track lives on
/// its album AND as a single (or an EP), so the page lists it twice — once
/// under the album, once under Singles — even though it is the same song.
/// A different videoId alone never keeps both rows here: the `yt:` row and
/// its downloaded file row are the same song too (see above).
///
/// Rule: same cleaned title + a shared credited artist + duration within
/// 3 s when both are known. Genuinely different versions survive because
/// their titles differ ("(Live)", "(Acoustic)" are not stripped by
/// [_cleanTitle]) or their durations differ clearly.
///
/// Home: the kept copy is the one whose album holds the most songs on the
/// page (the real album beats the single), then a file row over an online
/// row (it plays offline), then the newest year. Tapping the kept row
/// plays the downloaded file when one exists: an online row still resolves
/// to its local twin (OnlinePlayback.localTwin) and keeps the downloaded
/// check through its videoId.
List<Song> dedupeArtistSongs(List<Song> songs) {
  if (songs.length < 2) return songs;
  // Album-group size per normalized album key: the "home" ranking.
  final albumFreq = <String, int>{};
  for (final s in songs) {
    final key = normalizeAlbumKey(s.album);
    if (key.isNotEmpty) albumFreq[key] = (albumFreq[key] ?? 0) + 1;
  }
  final byTitle = <String, List<Song>>{};
  final kept = <Song>[];
  for (final song in songs) {
    final bucket = byTitle.putIfAbsent(_cleanTitle(song.title), () => []);
    var twinIndex = -1;
    for (var i = 0; i < bucket.length; i++) {
      if (_sameSongIgnoringAlbum(bucket[i], song)) {
        twinIndex = i;
        break;
      }
    }
    if (twinIndex < 0) {
      bucket.add(song);
      kept.add(song);
      continue;
    }
    final keptTwin = bucket[twinIndex];
    if (_prefersArtistCopy(song, keptTwin, albumFreq)) {
      bucket[twinIndex] = song;
      kept[kept.indexOf(keptTwin)] = song;
    }
  }
  return kept;
}

/// Same song for the artist page, ignoring which album each row names.
bool _sameSongIgnoringAlbum(Song a, Song b) {
  if (_cleanTitle(a.title) != _cleanTitle(b.title)) return false;
  final aArtists = creditedArtists(a).map((n) => n.toLowerCase()).toSet();
  final bArtists = creditedArtists(b).map((n) => n.toLowerCase()).toSet();
  if (aArtists.intersection(bArtists).isEmpty) return false;
  final aDur = a.duration;
  final bDur = b.duration;
  if (aDur != null && bDur != null && (aDur - bDur).abs() > 3000) {
    return false;
  }
  return true;
}

/// Whether [candidate] should replace [current] as the single copy of a
/// song on the artist page.
bool _prefersArtistCopy(
  Song candidate,
  Song current,
  Map<String, int> albumFreq,
) {
  final cFreq = albumFreq[normalizeAlbumKey(candidate.album)] ?? 0;
  final kFreq = albumFreq[normalizeAlbumKey(current.album)] ?? 0;
  if (cFreq != kFreq) return cFreq > kFreq;
  if (candidate.isRemote != current.isRemote) return !candidate.isRemote;
  final cYear = candidate.year ?? 0;
  final kYear = current.year ?? 0;
  if (cYear != kYear) return cYear > kYear;
  return false;
}

/// The local row for an online song (used to prefer the downloaded file
/// when an online Top Songs list is shown): same video first, then the
/// same song by title/artist/duration.
Song? findArtistPageTwin(List<Song> local, Song online) {
  final videoId = online.videoId;
  if (videoId != null) {
    for (final s in local) {
      if (s.videoId == videoId) return s;
    }
  }
  for (final s in local) {
    if (_sameSongIgnoringAlbum(s, online)) return s;
  }
  return null;
}
