import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:looper_player/core/theme/app_fonts.dart';
import 'package:looper_player/features/playback/data/crossmix/crossmix_settings.dart';
import 'package:looper_player/features/playback/domain/crossmix_models.dart';
import 'package:looper_player/features/playback/presentation/providers/playback/playback_notifier.dart';
import 'package:looper_player/features/settings/presentation/providers/settings_notifier.dart';
import 'package:looper_player/l10n/app_localizations.dart';
import '../settings_widgets.dart';

class FadePlayPauseStopTile extends ConsumerWidget {
  const FadePlayPauseStopTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(LucideIcons.music),
      title: Text(l10n.fadePlayPauseStop, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.fadePlayPauseStopDesc, style: _tileSubtitleStyle()),
      ),
      value: settings.fadePlayPauseStop,
      onChanged: (value) {
        ref.read(settingsProvider.notifier).updateFadePlayPauseStop(value);
      },
    );
  }
}

class FadeDurationSlider extends ConsumerWidget {
  const FadeDurationSlider({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SettingsSliderTile(
      icon: LucideIcons.sliders,
      title: l10n.fadeDuration,
      subtitle: l10n.fadeDurationDesc,
      value: settings.playPauseStopFadeLength.toDouble(),
      min: 10,
      max: 1000,
      divisions: 99,
      suffix: 'ms',
      onChanged: (value) {
        ref
            .read(settingsProvider.notifier)
            .updatePlayPauseStopFadeLength(value.round());
      },
    );
  }
}

class FadeModePickerTile extends ConsumerWidget {
  const FadeModePickerTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final crossmix = ref.watch(crossmixSettingsProvider);
    final l10n = AppLocalizations.of(context)!;
    final accent = Theme.of(context).colorScheme.primary;

    Future<void> pick(CrossmixMode mode) async {
      await ref.read(crossmixSettingsProvider.notifier).setMode(mode);
      if (mode == CrossmixMode.automix) {
        ref.read(playbackProvider.notifier).reorderUpcomingByBpm();
      }
    }

    Widget option({
      required CrossmixMode mode,
      required IconData icon,
      required String title,
      required String desc,
    }) {
      final selected = crossmix.mode == mode;
      return InkWell(
        onTap: () => pick(mode),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                icon,
                color: selected ? accent : Colors.white54,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: _tileTitleStyle()),
                    Text(desc, style: _tileSubtitleStyle()),
                  ],
                ),
              ),
              Radio<CrossmixMode>(
                value: mode,
                groupValue: crossmix.mode,
                activeColor: accent,
                onChanged: (value) {
                  if (value != null) pick(value);
                },
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: const Icon(LucideIcons.gitCompare),
          title: Text(l10n.fadeMode, style: _tileTitleStyle()),
        ),
        option(
          mode: CrossmixMode.off,
          icon: LucideIcons.power,
          title: l10n.fadeModeOff,
          desc: l10n.fadeModeOffDesc,
        ),
        option(
          mode: CrossmixMode.auto,
          icon: LucideIcons.sparkles,
          title: l10n.fadeModeAuto,
          desc: l10n.fadeModeAutoDesc,
        ),
        option(
          mode: CrossmixMode.fixed,
          icon: LucideIcons.sliders,
          title: l10n.fadeModeFixed,
          desc: l10n.fadeModeFixedDesc,
        ),
        option(
          mode: CrossmixMode.automix,
          icon: LucideIcons.disc,
          title: l10n.fadeModeAutomix,
          desc: l10n.fadeModeAutomixDesc,
        ),
      ],
    );
  }
}

class CrossfadeDurationSlider extends ConsumerWidget {
  const CrossfadeDurationSlider({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final crossmix = ref.watch(crossmixSettingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SettingsSliderTile(
      icon: LucideIcons.sliders,
      title: l10n.crossfadeDuration,
      subtitle: l10n.crossfadeDurationDesc,
      value: crossmix.durationSeconds,
      min: 1.0,
      max: 12.0,
      divisions: 11,
      suffix: 's',
      onChanged: (value) {
        ref.read(crossmixSettingsProvider.notifier).setDurationSeconds(value);
      },
    );
  }
}

class ManageAudioFocusTile extends ConsumerWidget {
  const ManageAudioFocusTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(LucideIcons.phoneCall),
      title: Text(l10n.manageAudioFocusTitle, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.manageAudioFocusDesc, style: _tileSubtitleStyle()),
      ),
      value: settings.audioFocus,
      onChanged: (value) {
        ref.read(settingsProvider.notifier).updateAudioFocus(value);
      },
    );
  }
}

class ResumeAfterCallTile extends ConsumerWidget {
  const ResumeAfterCallTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(LucideIcons.phoneCall),
      title: Text(l10n.resumeAfterCallTitle, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.resumeAfterCallDesc, style: _tileSubtitleStyle()),
      ),
      value: settings.resumeAfterCall,
      onChanged: (value) {
        ref.read(settingsProvider.notifier).updateResumeAfterCall(value);
      },
    );
  }
}

class ResumeOnStartTile extends ConsumerWidget {
  const ResumeOnStartTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    // Nothing to resume unless the queue is remembered.
    final enabled = settings.persistQueue;
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: SwitchListTile(
        secondary: const Icon(LucideIcons.power),
        title: Text(l10n.resumeOnStartTitle, style: _tileTitleStyle()),
        subtitle: settingsDesc(
          context,
          Text(l10n.resumeOnStartDesc, style: _tileSubtitleStyle()),
        ),
        value: settings.resumeOnStart,
        onChanged: enabled
            ? (value) {
                ref.read(settingsProvider.notifier).updateResumeOnStart(value);
              }
            : null,
      ),
    );
  }
}

class PersistQueueTile extends ConsumerWidget {
  const PersistQueueTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(LucideIcons.save),
      title: Text(l10n.persistQueueTitle, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.persistQueueDesc, style: _tileSubtitleStyle()),
      ),
      value: settings.persistQueue,
      onChanged: (value) {
        ref.read(settingsProvider.notifier).updatePersistQueue(value);
      },
    );
  }
}

class SearchPlaysOnlySongTile extends ConsumerWidget {
  const SearchPlaysOnlySongTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final value = ref.watch(
      settingsProvider.select((s) => s.searchPlaysOnlySong),
    );
    return SwitchListTile(
      secondary: const Icon(LucideIcons.search),
      title: Text(l10n.searchPlaysOnlySongTitle, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.searchPlaysOnlySongDesc, style: _tileSubtitleStyle()),
      ),
      value: value,
      onChanged: (value) {
        ref.read(settingsProvider.notifier).updateSearchPlaysOnlySong(value);
      },
    );
  }
}

class KeepSongProgressTile extends ConsumerWidget {
  const KeepSongProgressTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(LucideIcons.history),
      title: Text(l10n.keepSongProgressTitle, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.keepSongProgressDesc, style: _tileSubtitleStyle()),
      ),
      value: settings.keepSongProgress,
      onChanged: (value) {
        ref.read(settingsProvider.notifier).updateKeepSongProgress(value);
      },
    );
  }
}

class ShuffleTile extends ConsumerWidget {
  const ShuffleTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          secondary: const Icon(LucideIcons.shuffle),
          title: Text(l10n.shuffleTitle, style: _tileTitleStyle()),
          subtitle: settingsDesc(
            context,
            Text(
              settings.shuffle
                  ? l10n.shuffleEnabledDesc
                  : l10n.shuffleDisabledDesc,
              style: _tileSubtitleStyle(),
            ),
          ),
          value: settings.shuffle,
          onChanged: (value) {
            ref.read(settingsProvider.notifier).updateShuffle(value);
          },
        ),
        Padding(
          padding: const EdgeInsets.only(left: 72, right: 16, bottom: 12),
          child: Text(
            l10n.shuffleSwitchingDesc,
            style: AppFonts.settingsStyle(
              color: Colors.white30,
              fontSize: 11,
              fontStyle: FontStyle.italic,
            ),
          ),
        ),
      ],
    );
  }
}

class ResumeOnBluetoothConnectTile extends ConsumerWidget {
  const ResumeOnBluetoothConnectTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final l10n = AppLocalizations.of(context)!;
    return SwitchListTile(
      secondary: const Icon(LucideIcons.bluetooth),
      title: Text(l10n.resumeOnBluetoothConnectTitle, style: _tileTitleStyle()),
      subtitle: settingsDesc(
        context,
        Text(l10n.resumeOnBluetoothConnectDesc, style: _tileSubtitleStyle()),
      ),
      value: settings.resumeOnBluetoothConnect,
      onChanged: (value) {
        ref
            .read(settingsProvider.notifier)
            .updateResumeOnBluetoothConnect(value);
      },
    );
  }
}

TextStyle _tileTitleStyle() =>
    AppFonts.settingsStyle(color: Colors.white, fontWeight: FontWeight.w500);

TextStyle _tileSubtitleStyle() =>
    AppFonts.settingsStyle(color: Colors.white54, fontSize: 12);
