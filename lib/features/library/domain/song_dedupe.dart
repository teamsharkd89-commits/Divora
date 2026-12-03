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
