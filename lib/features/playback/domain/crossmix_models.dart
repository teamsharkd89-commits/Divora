import 'dart:math' as math;
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/settings/domain/app_defaults.dart';

/// Available transition blend styles for Crossmix.
enum TransitionStyle {
  /// Equal-power sinusoidal crossfade (sin/cos curves, total power = 1.0).
  equalPower,

  /// Bass hand-off: lowpass / highpass crossover at 200 Hz.
  bassSwap,

  /// Filter ride: exponential frequency sweep across the overlap.
  filterRide,

  /// Gapless transition for consecutive album tracks.
  gapless,

  /// Clean direct cut.
  cut,
}

/// The one "Fundido" mode, Prism-style. It replaces the three old toggles
/// (crossfade / smart transitions / beat mixing): one choice, one behaviour.
enum CrossmixMode {
  /// No overlap: the next song is pre-loaded and swapped in exactly when
  /// the current one ends (gapless hand-over).
  off,

  /// The overlap adapts to how the songs end and begin: the outgoing
  /// song's fade-out, else the incoming song's quiet intro (max 4 s),
  /// else 1.5 s; 6 s when neither song has been analysed yet.
  auto,

  /// The same overlap duration every time (1-12 s, from settings).
  fixed,

  /// DJ moves: everything Automático does, plus tempo matching (the slower
  /// song is sped up at most 10%, key locked) and a bass hand-off when the
  /// tempos are compatible. Needs BPM data from on-device analysis, so it
  /// only beat-matches songs already analysed (downloaded / cached audio).
  automix;

  static CrossmixMode fromName(String? name) => switch (name) {
    'auto' => CrossmixMode.auto,
    'fixed' => CrossmixMode.fixed,
    'automix' => CrossmixMode.automix,
    _ => CrossmixMode.off,
  };
}

/// Settings for Crossmix audio transitions.
class CrossmixSettings {
  const CrossmixSettings({
    this.mode = CrossmixMode.auto,
    this.durationSeconds = AppDefaults.crossmixDurationSeconds,
  });

  /// The selected Fundido mode.
  final CrossmixMode mode;

  /// Duration of the transition in seconds for [CrossmixMode.fixed]
  /// (clamped to 1.0 .. 12.0). Automático and Automix compute their own
  /// overlap from the analysis; Desactivado uses none.
  final double durationSeconds;

  /// Master switch for crossfade transitions between songs.
  bool get crossfadeEnabled => mode != CrossmixMode.off;

  /// Cue points without beat matching (skips silence, respects lyrics
  /// lines): Automático and Automix.
  bool get smartTransitions =>
      mode == CrossmixMode.auto || mode == CrossmixMode.automix;

  /// Beat-matched transitions: Automix only.
  bool get beatMixing => mode == CrossmixMode.automix;

  Duration get duration =>
      Duration(milliseconds: (durationSeconds.clamp(1.0, 12.0) * 1000).round());

  CrossmixSettings copyWith({
    CrossmixMode? mode,
    double? durationSeconds,
  }) => CrossmixSettings(
    mode: mode ?? this.mode,
    durationSeconds: durationSeconds ?? this.durationSeconds,
  );

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'durationSeconds': durationSeconds,
  };

  factory CrossmixSettings.fromJson(Map<String, dynamic> json) {
    final modeName = json['mode'] as String?;
    final durationSeconds =
        (json['durationSeconds'] as num?)?.toDouble().clamp(1.0, 12.0) ?? 6.0;
    if (modeName != null) {
      return CrossmixSettings(
        mode: CrossmixMode.fromName(modeName),
        durationSeconds: durationSeconds,
      );
    }
    // Legacy (pre-3.2.18): three toggles. The old defaults (everything on)
    // migrate to Automix; off stays off.
    final enabled = json['crossfadeEnabled'] as bool? ?? false;
    final smart = json['smartTransitions'] as bool? ?? true;
    final beat = json['beatMixing'] as bool? ?? true;
    final mode = !enabled
        ? CrossmixMode.off
        : beat
        ? CrossmixMode.automix
        : smart
        ? CrossmixMode.auto
        : CrossmixMode.fixed;
    return CrossmixSettings(mode: mode, durationSeconds: durationSeconds);
  }
}

/// Cached analysis data for a song (cue points & beat info).
class CrossmixAnalysis {
  const CrossmixAnalysis({
    required this.songId,
    required this.leadInMs,
    required this.leadOutMs,
    required this.hasFadeOut,
    this.fadeOutMs = 0,
    this.bpm,
    this.tempoConfidence,
    this.beatGridMs = const [],
    this.energyProfile = const [],
    this.integratedLufs,
    this.truePeak,
    this.fileSize,
    this.analyzedAt,
  });

  final int songId;

  /// First sound timestamp in milliseconds (skips silent intro).
  final int leadInMs;

  /// Last real-music timestamp in milliseconds (-45 dB below peak, skips silent outro).
  final int leadOutMs;

  /// True if the song's ending naturally fades out.
  final bool hasFadeOut;

  /// Length of the final fade-out in milliseconds (0 when the song does
  /// not fade out). Automático uses it as the overlap length.
  final int fadeOutMs;

  /// Estimated tempo in BPM (beats per minute).
  final double? bpm;

  /// Confidence of tempo estimate (0.0 to 1.0). Below 0.35, beat matching is skipped.
  final double? tempoConfidence;

  /// Periodic beat timestamps in milliseconds around mix regions (first
  /// and last 20 seconds of the track).
  final List<int> beatGridMs;

  /// Per-second RMS energy values normalized relative to peak (0.0 to 1.0).
  final List<double> energyProfile;

  /// Integrated loudness of the whole track in LUFS (EBU R128 scan), for
  /// future volume normalisation of files without ReplayGain tags.
  final double? integratedLufs;

  /// Highest inter-sample (true) peak, linear (1.0 = full scale).
  final double? truePeak;

  final int? fileSize;
  final int? analyzedAt;

  Duration get leadIn => Duration(milliseconds: math.max(0, leadInMs));
  Duration get leadOut => Duration(milliseconds: math.max(0, leadOutMs));
  Duration get fadeOut => Duration(milliseconds: math.max(0, fadeOutMs));

  /// Duration of the final monotonic energy decline in a per-second RMS
  /// profile, in milliseconds (0 when the song does not fade out). A fade
  /// is a decline of at least 2 seconds ending well below the track peak;
  /// a short rise (up to 5%) counts as noise, not the end of the fade.
  static int fadeOutDurationMs(List<double> energyProfile) {
    if (energyProfile.length < 3) return 0;
    var seconds = 0;
    for (var i = energyProfile.length - 1; i > 0; i--) {
      if (energyProfile[i] <= energyProfile[i - 1] * 1.05) {
        seconds++;
      } else {
        break;
      }
    }
    if (seconds < 2) return 0;
    final peak = energyProfile.reduce(math.max);
    if (energyProfile.last >= peak * 0.6) return 0;
    return math.min(seconds, 12) * 1000;
  }

  Map<String, dynamic> toJson() => {
    'songId': songId,
    'leadInMs': leadInMs,
    'leadOutMs': leadOutMs,
    'hasFadeOut': hasFadeOut,
    if (fadeOutMs > 0) 'fadeOutMs': fadeOutMs,
    if (bpm != null) 'bpm': bpm,
    if (tempoConfidence != null) 'tempoConfidence': tempoConfidence,
    if (beatGridMs.isNotEmpty) 'beatGridMs': beatGridMs,
    if (energyProfile.isNotEmpty) 'energyProfile': energyProfile,
    if (integratedLufs != null) 'integratedLufs': integratedLufs,
    if (truePeak != null) 'truePeak': truePeak,
    if (fileSize != null) 'fileSize': fileSize,
    if (analyzedAt != null) 'analyzedAt': analyzedAt,
  };

  factory CrossmixAnalysis.fromJson(Map<String, dynamic> json) =>
      CrossmixAnalysis(
        songId: json['songId'] as int? ?? 0,
        leadInMs: json['leadInMs'] as int? ?? 0,
        leadOutMs: json['leadOutMs'] as int? ?? 0,
        hasFadeOut: json['hasFadeOut'] as bool? ?? false,
        fadeOutMs: (json['fadeOutMs'] as num?)?.toInt() ?? 0,
        bpm: (json['bpm'] as num?)?.toDouble(),
        tempoConfidence: (json['tempoConfidence'] as num?)?.toDouble(),
        beatGridMs:
            (json['beatGridMs'] as List?)
                ?.map((e) => (e as num).toInt())
                .toList() ??
            const [],
        energyProfile:
            (json['energyProfile'] as List?)
                ?.map((e) => (e as num).toDouble())
                .toList() ??
            const [],
        integratedLufs: (json['integratedLufs'] as num?)?.toDouble(),
        truePeak: (json['truePeak'] as num?)?.toDouble(),
        fileSize: json['fileSize'] as int?,
        analyzedAt: json['analyzedAt'] as int?,
      );
}

/// An executable transition plan between two consecutive songs.
class TransitionPlan {
  const TransitionPlan({
    required this.outgoingSong,
    required this.incomingSong,
    required this.style,
    required this.outgoingTriggerOffset,
    required this.incomingStartOffset,
    required this.overlapDuration,
    this.speedAdjustment = 1.0,
    this.swapProgress = 0.5,
    this.filterCutoffHz,
    this.incomingBpm,
  });

  final Song outgoingSong;
  final Song incomingSong;
  final TransitionStyle style;

  /// Playback position on the outgoing song when the transition should begin.
  final Duration outgoingTriggerOffset;

  /// Start position within the incoming song (skipping silent lead-in).
  final Duration incomingStartOffset;

  /// Duration of the dual-player audio overlap.
  final Duration overlapDuration;

  /// Tempo adjustment factor applied to slower song (between 1.0 and 1.10).
  final double speedAdjustment;

  /// Progress fraction (0.0 to 1.0) where now-playing and media session swap occurs.
  final double swapProgress;

  /// Filter crossover cutoff frequency in Hz for bass swap / filter ride.
  final double? filterCutoffHz;

  /// The incoming song's tempo, for easing a beat-match speed-up back.
  final double? incomingBpm;

  /// Equal power volume gain for outgoing player at normalized progress t (0.0 .. 1.0).
  /// Uses cos(t * pi / 2) with -3dB compensation factor (1 / sqrt(2) at midpoint).
  static double calculateOutgoingGain(double t) {
    final progress = t.clamp(0.0, 1.0);
    return math.cos(progress * math.pi / 2.0);
  }

  /// Equal power volume gain for incoming player at normalized progress t (0.0 .. 1.0).
  /// Uses sin(t * pi / 2) with -3dB compensation factor.
  static double calculateIncomingGain(double t) {
    final progress = t.clamp(0.0, 1.0);
    return math.sin(progress * math.pi / 2.0);
  }

  /// Whether this plan is an active crossfade overlap.
  bool get hasOverlap =>
      overlapDuration > Duration.zero &&
      style != TransitionStyle.gapless &&
      style != TransitionStyle.cut;
}
