import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:isar_community/isar.dart';
import 'package:looper_player/core/services/storage/db_service.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/artwork/data/animated_artwork_service.dart';
import 'package:looper_player/features/artwork/data/spotify_canvas_artwork.dart';
import 'package:looper_player/features/artwork/data/youtube_video_artwork.dart';
import 'package:looper_player/features/artwork/domain/animated_artwork_models.dart';
import 'package:looper_player/features/library/domain/models/models.dart';

/// The state of a canvas scan (Settings > Gestión de música >
/// Carpetas y escaneo > Escanear Canvas).
class CanvasScanState {
  const CanvasScanState({
    this.scanning = false,
    this.finished = false,
    this.total = 0,
    this.checked = 0,
    this.downloaded = 0,
    this.replaced = 0,
    this.alreadyHad = 0,
    this.noCanvas = 0,
    this.currentLabel = '',
    this.error,
  });

  /// A scan is running right now.
  final bool scanning;

  /// The last run ended (finished, cancelled or failed).
  final bool finished;

  /// Songs to check in this run.
  final int total;

  /// Songs checked so far.
  final int checked;

  /// Songs whose canvas for the selected source was found and saved
  /// during this run (replaced ones included).
  final int downloaded;

  /// Of [downloaded], the ones that previously showed a different
  /// source's motion entry.
  final int replaced;

  /// Songs that already had the selected source's canvas with its video
  /// file before this run.
  final int alreadyHad;

  /// Songs with no canvas in the selected source.
  final int noCanvas;

  /// "Artist – Title" of the song being checked, or '' when idle.
  final String currentLabel;

  /// 'noNetwork' when animated artwork is off or the link is metered,
  /// 'error' on an unexpected failure, null otherwise.
  final String? error;

  CanvasScanState copyWith({
    bool? scanning,
    bool? finished,
    int? total,
    int? checked,
    int? downloaded,
    int? replaced,
    int? alreadyHad,
    int? noCanvas,
    String? currentLabel,
    String? error,
  }) {
    return CanvasScanState(
      scanning: scanning ?? this.scanning,
      finished: finished ?? this.finished,
      total: total ?? this.total,
      checked: checked ?? this.checked,
      downloaded: downloaded ?? this.downloaded,
      replaced: replaced ?? this.replaced,
      alreadyHad: alreadyHad ?? this.alreadyHad,
      noCanvas: noCanvas ?? this.noCanvas,
      currentLabel: currentLabel ?? this.currentLabel,
      error: error ?? this.error,
    );
  }
}

enum _ScanOutcome { alreadyHad, downloaded, replaced, noCanvas }

class CanvasScanNotifier extends Notifier<CanvasScanState> {
  bool _cancel = false;

  @override
  CanvasScanState build() => const CanvasScanState();

  /// Starts a scan, unless one is already running. Reads the canvas
  /// source the user selected (Spotify / Apple / YouTube) and, song by
  /// song, checks whether it has a canvas for that source; missing or
  /// outdated ones are downloaded, and a canvas from another source is
  /// replaced when the selected source has one. Runs in the background:
  /// the UI only watches [state], and the scan yields between songs so
  /// the app never freezes. [cancel] stops it after the current song.
  Future<void> start() async {
    if (state.scanning) return;
    _cancel = false;
    final service = AnimatedArtworkService.instance;
    // Network policy first: with animated artwork off (or Wi-Fi only on
    // a metered link) there is nothing to download.
    if (!await service.isNetworkPermitted()) {
      state = state.copyWith(finished: true, error: 'noNetwork');
      return;
    }
    final source = AnimatedArtworkSettingsNotifier.current.source;
    state = const CanvasScanState(scanning: true);
    try {
      // Misses recorded while the canvas fetch was broken would block
      // every song they cover: a scan re-checks everything from scratch.
      if (source.usesSpotify) {
        await SpotifyCanvasArtwork.clearMisses();
      }
      final rows = await DbService.isar.songs.where().findAll();
      final seen = <String>{};
      final songs = <Song>[];
      for (final song in rows) {
        final artist = (song.artist ?? '').trim();
        if (artist.isEmpty || song.title.trim().isEmpty) continue;
        final key = SpotifyCanvasArtwork.trackKey(artist, song.title);
        if (seen.add(key)) songs.add(song);
      }
      state = state.copyWith(total: songs.length);
      var checked = 0;
      var downloaded = 0;
      var replaced = 0;
      var alreadyHad = 0;
      var noCanvas = 0;
      for (final song in songs) {
        if (_cancel) break;
        final artist = (song.artist ?? '').trim();
        state = state.copyWith(
          checked: checked,
          currentLabel: '$artist – ${song.title}',
        );
        final outcome = await _scanSong(song, source);
        checked++;
        switch (outcome) {
          case _ScanOutcome.alreadyHad:
            alreadyHad++;
          case _ScanOutcome.downloaded:
            downloaded++;
          case _ScanOutcome.replaced:
            downloaded++;
            replaced++;
          case _ScanOutcome.noCanvas:
            noCanvas++;
        }
        state = state.copyWith(
          checked: checked,
          downloaded: downloaded,
          replaced: replaced,
          alreadyHad: alreadyHad,
          noCanvas: noCanvas,
        );
        // Yield so the UI stays responsive between songs.
        await Future<void>.delayed(Duration.zero);
        // Network policy can change mid-scan (mode, Wi-Fi): re-check
        // every so often and stop cleanly instead of downloading
        // against the user's setting.
        if (checked % 25 == 0 && !await service.isNetworkPermitted()) {
          break;
        }
      }
      state = state.copyWith(
        scanning: false,
        finished: true,
        checked: checked,
        downloaded: downloaded,
        replaced: replaced,
        alreadyHad: alreadyHad,
        noCanvas: noCanvas,
        currentLabel: '',
      );
    } catch (e) {
      LoggerHelper.write('Canvas scan failed', e);
      state = state.copyWith(scanning: false, finished: true, error: 'error');
    }
  }

  /// Stops the running scan after the current song finishes.
  void cancel() {
    _cancel = true;
  }

  /// Checks one song against [source] and downloads its canvas when it
  /// is missing or from another source.
  Future<_ScanOutcome> _scanSong(
    Song song,
    AnimatedArtworkSource source,
  ) async {
    final service = AnimatedArtworkService.instance;
    final artist = (song.artist ?? '').trim();
    final title = song.title.trim();
    final want = _sourceName(source);
    final spotifyKey = SpotifyCanvasArtwork.trackKey(artist, title);
    final songKey = service.keyForSong(song);

    // What the song already has, before this scan touches it.
    final beforeSpotify = await service.getCached(spotifyKey);
    final beforeSong = await service.getCached(songKey);
    bool hasLocal(AnimatedArtwork? a) =>
        a != null &&
        a.hasMotion &&
        ((a.localPathSquare?.isNotEmpty ?? false) ||
            (a.localPathTall?.isNotEmpty ?? false));

    // The entry this source would use (the per-track one for Spotify,
    // the song key for the rest).
    final AnimatedArtwork? beforeSelected =
        want == 'spotify' ? beforeSpotify : beforeSong;
    final selectedMatches = beforeSelected != null &&
        beforeSelected.hasMotion &&
        _matchesSource(beforeSelected, want);
    if (selectedMatches && hasLocal(beforeSelected)) {
      return _ScanOutcome.alreadyHad;
    }
    // Another source's motion entry is showing for this song right now.
    final hadOther = beforeSong != null &&
        beforeSong.hasMotion &&
        !_matchesSource(beforeSong, want);

    AnimatedArtwork? found;
    if (source.usesSpotify) {
      found = await service.resolveSpotifyForSong(song);
    }
    if (found == null && source.usesApple) {
      found = await service.resolveForSong(song);
    }
    if (found == null && source.usesYoutube && song.isOnline) {
      found = await _resolveYoutubeForSong(song);
    }
    if (found == null || !found.hasMotion) return _ScanOutcome.noCanvas;
    // The entry may be cached without its file (URL only): fetch the
    // video now so the canvas plays offline too.
    final saved = await service.downloadArtworkMediaForOffline(found);
    final entry = saved ?? found;
    final hasFile = (entry.localPathSquare?.isNotEmpty ?? false) ||
        (entry.localPathTall?.isNotEmpty ?? false);
    if (!hasFile && selectedMatches) {
      // The selected source's canvas was already cached and its file
      // still could not be saved: nothing new was found.
      return _ScanOutcome.alreadyHad;
    }
    if (hadOther) return _ScanOutcome.replaced;
    return _ScanOutcome.downloaded;
  }

  /// The song's own YouTube Music video as a saved motion entry (online
  /// songs only), the same shape the download-time chain stores.
  Future<AnimatedArtwork?> _resolveYoutubeForSong(Song song) async {
    final service = AnimatedArtworkService.instance;
    final yt = await YoutubeVideoArtwork.resolve(song);
    if (yt == null || !yt.hasMotion) return null;
    final art = AnimatedArtwork(
      key: service.keyForSong(song),
      artist: song.artist,
      album: song.album,
      urlSquare: yt.urlSquare,
      urlTall: yt.urlTall,
      urlWide: yt.urlWide,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
      hasMotion: true,
      source: 'youtube',
    );
    await service.saveArtwork(art);
    return art;
  }

  static String _sourceName(AnimatedArtworkSource source) {
    if (source.usesSpotify) return 'spotify';
    if (source.usesApple) return 'apple';
    return 'youtube';
  }

  static bool _isYoutubeUrl(String? url) =>
      url != null && url.contains('googlevideo');

  /// True when [a] is a canvas from [want] ('spotify', 'apple',
  /// 'youtube'). A stamped entry is trusted; a legacy one (no stamp) is
  /// judged by its key and URL: Spotify canvases live under a per-track
  /// key with a tall mp4 only, YouTube videos point at googlevideo, the
  /// rest is Apple.
  static bool _matchesSource(AnimatedArtwork a, String want) {
    if (a.source != null) return a.source == want;
    if (want == 'spotify') {
      return a.key.startsWith('track:') &&
          a.urlSquare == null &&
          a.urlTall != null;
    }
    final yt = _isYoutubeUrl(a.urlSquare) || _isYoutubeUrl(a.urlTall);
    return want == 'youtube' ? yt : !yt;
  }
}

final canvasScanProvider =
    NotifierProvider<CanvasScanNotifier, CanvasScanState>(
      CanvasScanNotifier.new,
    );
