import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:looper_player/core/utils/logger_helper.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/online/data/online_cache.dart';
import 'package:looper_player/features/online/data/online_playback.dart';
import 'package:looper_player/features/playback/data/crossmix/beat_tracker.dart';
import 'package:looper_player/features/playback/domain/crossmix_models.dart';

/// On-device analysis for Crossmix, using the audio the phone already has.
///
/// The mpv kit decodes a local file in the background and hands back a
/// ~2000-bin mono RMS envelope ([WaveformData]) plus an EBU R128 loudness
/// scan ([LoudnessScan]) — no extra native dependency, no network, no
/// upload. From that envelope this service derives the cue data the
/// transition planner needs: first/last real sound (silence trim),
/// fade-out length, per-second energy, and a tempo estimate with a coarse
/// beat grid ([BeatTracker.analyzeEnvelope]).
///
/// Only files on disk are analysed: the local library and downloaded /
/// cached YouTube Music audio. A song that only exists as a stream has no
/// local file, so it gets no analysis and its transitions fall back to a
/// plain crossfade (see [localFilePath]).
///
/// The decode runs on a single headless [Player] (volume 0, never played,
/// no media session), one file at a time. Nothing else in the app uses the
/// kit's waveform / loudness-scan streams, so the process-global analyser
/// (last `open()` wins) never fights playback. A newer request supersedes
/// a decode still in flight instead of queueing behind it.
class CrossmixAnalysisService {
  CrossmixAnalysisService._();

  static final CrossmixAnalysisService instance = CrossmixAnalysisService._();

  /// -45 dB under peak amplitude counts as silence (10^(-45 / 20) ≈ 0.00562,
  /// the same value CueAnalyzer uses for WAV files).
  static const double silenceThresholdRatio = 0.005623;

  Player? _player;
  StreamSubscription<WaveformData?>? _waveSub;
  StreamSubscription<LoudnessScan?>? _scanSub;

  // A newer request supersedes a decode still in flight: the stale one
  // aborts at its next checkpoint instead of blocking the new one.
  int _generation = 0;

  /// The local file behind [song], or null when the song only exists as a
  /// stream. Local library rows use their own path; online rows resolve to
  /// their downloaded twin first, then to the played-stream cache.
  Future<String?> localFilePath(Song song) async {
    if (!song.isRemote) {
      final file = File(song.path);
      if (await file.exists()) return song.path;
      return null;
    }
    final twin = await OnlinePlayback.localTwin(song);
    if (twin != null) {
      final file = File(twin.path);
      if (await file.exists()) return twin.path;
    }
    final videoId = song.videoId;
    if (videoId != null) {
      final cached = await OnlineCache.instance.cachedPath(videoId);
      if (cached != null) {
        final file = File(cached);
        if (await file.exists()) return cached;
      }
    }
    return null;
  }

  /// Analyses [song] on the headless player. Returns null when there is no
  /// local file, the decode fails, it is superseded by a newer request, or
  /// [timeout] runs out. Never throws.
  Future<CrossmixAnalysis?> analyzeSong(
    Song song, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    if (song.id <= 0) return null;
    final path = await localFilePath(song);
    if (path == null) return null;
    final generation = ++_generation;
    try {
      return await _analyzeFile(
        song: song,
        path: path,
        generation: generation,
        timeout: timeout,
      );
    } catch (e) {
      LoggerHelper.write('CrossmixAnalysis: failed for "${song.title}"', e);
      return null;
    }
  }

  Future<CrossmixAnalysis?> _analyzeFile({
    required Song song,
    required String path,
    required int generation,
    required Duration timeout,
  }) async {
    final player = _player ??= _createPlayer();
    if (player == null) return null;

    final waveDone = Completer<WaveformData?>();
    final scanDone = Completer<LoudnessScan?>();
    await _waveSub?.cancel();
    await _scanSub?.cancel();
    _waveSub = player.stream.waveform.listen((wave) {
      if (wave == null || waveDone.isCompleted) return;
      // The final envelope arrives with decoding == false.
      if (!wave.decoding && wave.bins > 0) waveDone.complete(wave);
    });
    _scanSub = player.stream.loudnessScan.listen((scan) {
      if (scan == null || scanDone.isCompleted) return;
      if (scan.state == LoudnessScanState.ready ||
          scan.state == LoudnessScanState.failed ||
          scan.state == LoudnessScanState.unavailable) {
        scanDone.complete(scan);
      }
    });

    try {
      await player.open(Media(path), play: false);
      if (generation != _generation) return null;
      final wave = await waveDone.future.timeout(timeout);
      if (wave == null) return null;
      if (generation != _generation) return null;
      // The loudness scan usually lands with the envelope; give it a short
      // grace period, then continue with the envelope alone.
      LoudnessScan? scan;
      try {
        scan = await scanDone.future.timeout(const Duration(seconds: 10));
      } on TimeoutException {
        scan = null;
      }
      if (generation != _generation) return null;
      final fileSize = await File(path).length().catchError((_) => 0);
      return _analysisFromEnvelope(
        song: song,
        wave: wave,
        scan: scan,
        fileSize: fileSize,
      );
    } on TimeoutException {
      LoggerHelper.write('CrossmixAnalysis: timeout analysing "${song.title}"');
      return null;
    } finally {
      await _waveSub?.cancel();
      _waveSub = null;
      await _scanSub?.cancel();
      _scanSub = null;
      try {
        await player.stop();
      } catch (_) {}
    }
  }

  Player? _createPlayer() {
    try {
      // Volume 0 and never played: this player only decodes for analysis.
      final player = Player()..setVolume(0.0);
      return player;
    } catch (e) {
      LoggerHelper.write('CrossmixAnalysis: could not create player', e);
      return null;
    }
  }

  CrossmixAnalysis? _analysisFromEnvelope({
    required Song song,
    required WaveformData wave,
    required LoudnessScan? scan,
    required int fileSize,
  }) {
    final bins = wave.bins;
    final durationMs = wave.duration.inMilliseconds;
    if (bins < 10 || durationMs <= 0) return null;
    final binMs = durationMs / bins;
    // mpv does not always report RMS; fall back to the peak envelope.
    final rms =
        wave.rms ??
        Float32List.fromList([
          for (var i = 0; i < bins; i++) wave.max[i].abs(),
        ]);

    double peak = 0.0;
    for (var i = 0; i < bins; i++) {
      if (rms[i] > peak) peak = rms[i];
    }
    if (peak <= 0.0) return null; // Silent file: nothing to cue on.

    final threshold = peak * silenceThresholdRatio;
    var firstSound = bins - 1;
    for (var i = 0; i < bins; i++) {
      if (rms[i] >= threshold) {
        firstSound = i;
        break;
      }
    }
    var lastSound = 0;
    for (var i = bins - 1; i >= 0; i--) {
      if (rms[i] >= threshold) {
        lastSound = i;
        break;
      }
    }
    final leadInMs = (firstSound * binMs).round();
    final leadOutMs = ((lastSound + 1) * binMs).round();

    // Per-second energy profile (same shape as the WAV path).
    final numSeconds = math.max(1, (durationMs / 1000).ceil());
    final energyProfile = <double>[];
    for (var s = 0; s < numSeconds; s++) {
      final startBin = (s * 1000 / binMs).floor().clamp(0, bins);
      final endBin = (((s + 1) * 1000) / binMs).ceil().clamp(0, bins);
      double sum = 0.0;
      var count = 0;
      for (var i = startBin; i < endBin; i++) {
        sum += rms[i];
        count++;
      }
      energyProfile.add(count > 0 ? sum / count : 0.0);
    }

    final fadeOutMs = CrossmixAnalysis.fadeOutDurationMs(energyProfile);
    final beat = BeatTracker.analyzeEnvelope(rms, binDurationMs: binMs);
    // The planner only needs beats around the mix regions: the first and
    // last 20 seconds of the track.
    final beatGridMs = [
      for (final b in beat.beatTimestampsMs)
        if (b <= 20000 || b >= durationMs - 20000) b,
    ];

    final scanned = scan?.state == LoudnessScanState.ready;
    return CrossmixAnalysis(
      songId: song.id,
      leadInMs: leadInMs,
      leadOutMs: leadOutMs,
      hasFadeOut: fadeOutMs > 0,
      fadeOutMs: fadeOutMs,
      bpm: beat.confidence >= 0.35 ? beat.bpm : null,
      tempoConfidence: beat.confidence >= 0.35 ? beat.confidence : null,
      beatGridMs: beatGridMs,
      energyProfile: energyProfile,
      integratedLufs: scanned ? scan?.integrated : null,
      truePeak: scanned ? scan?.truePeak : null,
      fileSize: fileSize,
      analyzedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}
