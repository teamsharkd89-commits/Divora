import 'dart:async';
import 'dart:math' as math;

import 'package:looper_player/ui/widgets/common/setup_kit.dart';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:looper_player/core/motion/looper_scroll_physics.dart';
import 'package:looper_player/core/providers/navigation_provider.dart';
import 'package:looper_player/core/providers/providers.dart';
import 'package:looper_player/core/services/haptics/app_haptics.dart';
import 'package:looper_player/core/theme/app_fonts.dart';
import 'package:looper_player/features/analyze/presentation/providers/analyze_notifier.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/microg/presentation/providers/auth_provider.dart';
import 'package:looper_player/features/online/presentation/online_providers.dart';
import 'package:looper_player/features/settings/presentation/providers/settings_notifier.dart';
import 'package:looper_player/features/settings/presentation/screens/profile_card_store.dart';
import 'package:looper_player/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:looper_player/l10n/app_localizations.dart';
import 'package:looper_player/ui/widgets/common/scrolling_text.dart';
import 'package:looper_player/ui/widgets/sheets/app_bottom_sheet.dart';

/// Card fill used by the Account and Settings screens (Figma devvlooper).
// Opaque: 5% white over #0A0A0A, so the animated backdrop stays behind it.
const kAccountCard = Color(0xFF161616);
const _lime = Color(0xFFC0E200);

/// Name greeted on the Account screen: the user's own, else the signed-in
/// Google account's first name, else a neutral default.
String accountDisplayName(
  AppSettings s,
  AppLocalizations l10n, [
  String? accountName,
]) {
  if (s.userName.isNotEmpty) return s.userName;
  final first = accountName?.trim().split(' ').first ?? '';
  return first.isEmpty ? l10n.accountDefaultName : first;
}

/// Lets the user pick any image as their profile photo. The file is copied
/// into app support storage so it survives the source being moved/deleted.
Future<void> pickProfilePhoto(WidgetRef ref) async {
  try {
    final picked = (await FilePicker.pickFile(type: FileType.image))?.path;
    if (picked == null) return;
    final dest = await _newProfilePhotoPath(p.extension(picked));
    await File(picked).copy(dest);
    await ref.read(settingsProvider.notifier).updateUserPhotoPath(dest);
  } catch (_) {}
}

/// A fresh file path for the profile photo, the old one cleared away.
Future<String> _newProfilePhotoPath(String extension) async {
  final dir = Directory(
    p.join((await getApplicationSupportDirectory()).path, 'profile'),
  );
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);
  // New name per pick so Image.file doesn't serve the old cached photo.
  return p.join(
    dir.path,
    'photo_${DateTime.now().millisecondsSinceEpoch}$extension',
  );
}

/// Downloads [url] (the signed-in account's photo) and makes it the
/// profile photo, as if the user had picked it.
Future<void> saveProfilePhotoFromUrl(Settings settings, String url) async {
  final client = HttpClient();
  try {
    final response = await (await client.getUrl(Uri.parse(url))).close();
    final type = response.headers.contentType?.primaryType;
    if (response.statusCode != 200 || type != 'image') return;
    final dest = await _newProfilePhotoPath('.jpg');
    await response.pipe(File(dest).openWrite());
    await settings.updateUserPhotoPath(dest);
  } finally {
    client.close();
  }
}

Future<void> removeProfilePhoto(WidgetRef ref) async {
  final path = ref.read(settingsProvider).userPhotoPath;
  await ref.read(settingsProvider.notifier).updateUserPhotoPath('');
  try {
    if (path.isNotEmpty) await File(path).delete();
  } catch (_) {}
}

/// The user's photo, or a neutral person glyph until one is picked.
class ProfilePhoto extends ConsumerWidget {
  const ProfilePhoto({super.key, this.size = 62, this.radius = 5});

  final double size;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = ref.watch(settingsProvider.select((s) => s.userPhotoPath));
    final placeholder = Icon(
      LucideIcons.user,
      color: Colors.white.withValues(alpha: 0.3),
      size: size * 0.45,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: size,
        height: size,
        color: const Color(0xFF111111),
        child: path.isEmpty
            ? placeholder
            : Image.file(
                File(path),
                fit: BoxFit.cover,
                cacheWidth: (size * 3).round(),
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}

/// Settings > Account > "Profile photo" row: tap to pick, x to remove.
class ProfilePhotoTile extends ConsumerWidget {
  const ProfilePhotoTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final hasPhoto = ref.watch(
      settingsProvider.select((s) => s.userPhotoPath.isNotEmpty),
    );
    return ListTile(
      leading: const ProfilePhoto(size: 28, radius: 14),
      title: Text(l10n.accountPhoto),
      subtitle: Text(l10n.accountPhotoDesc),
      trailing: hasPhoto
          ? IconButton(
              tooltip: l10n.accountPhotoRemove,
              icon: const Icon(LucideIcons.x, size: 18),
              onPressed: () {
                AppHaptics.light();
                removeProfilePhoto(ref);
              },
            )
          : const Icon(LucideIcons.chevronRight, size: 18),
      onTap: () {
        AppHaptics.light();
        pickProfilePhoto(ref);
      },
    );
  }
}

Future<void> showEditNameDialog(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  final controller = TextEditingController(
    text: ref.read(settingsProvider).userName,
  );
  void submit(BuildContext dialogContext) {
    ref.read(settingsProvider.notifier).updateUserName(controller.text);
    Navigator.pop(dialogContext);
  }

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      backgroundColor: Theme.of(dialogContext).colorScheme.surfaceContainer,
      title: Text(l10n.accountEditName),
      content: TextField(
        controller: controller,
        autofocus: true,
        maxLength: 24,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => submit(dialogContext),
        decoration: InputDecoration(hintText: l10n.accountNameHint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () => submit(dialogContext),
          child: Text(l10n.save),
        ),
      ],
    ),
  );
  controller.dispose();
}

/// Settings > Account > "Your name" row.
/// Settings > Account: the profile photo in place of the person icon in
/// the Home, Songs and Library top bars.
class HeaderProfilePhotoTile extends ConsumerWidget {
  const HeaderProfilePhotoTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final show = ref.watch(
      settingsProvider.select((s) => s.showHeaderProfilePhoto),
    );
    return SwitchListTile(
      secondary: const Icon(LucideIcons.circleUser),
      title: Text(l10n.headerProfilePhoto),
      subtitle: Text(l10n.headerProfilePhotoDesc),
      value: show,
      onChanged: (value) {
        AppHaptics.light();
        ref.read(settingsProvider.notifier).updateHeaderProfilePhoto(value);
      },
    );
  }
}

/// The round profile photo for a [size] top-bar button, or null when there
/// is none or the user turned it off (the button keeps its person icon).
Widget? headerProfilePhoto(WidgetRef ref, double size) {
  final show = ref.watch(
    settingsProvider.select(
      (s) => s.showHeaderProfilePhoto && s.userPhotoPath.isNotEmpty,
    ),
  );
  return show ? ProfilePhoto(size: size, radius: size / 2) : null;
}

class AccountNameTile extends ConsumerWidget {
  const AccountNameTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final name = ref.watch(settingsProvider.select((s) => s.userName));
    return ListTile(
      leading: const Icon(LucideIcons.userPen),
      title: Text(l10n.accountEditName),
      subtitle: Text(name.isEmpty ? l10n.accountEditNameDesc : name),
      trailing: const Icon(LucideIcons.chevronRight, size: 18),
      onTap: () {
        AppHaptics.light();
        showEditNameDialog(context, ref);
      },
    );
  }
}

/// Minutes listened today, summed from the play-event log.
final _todayListenedProvider = Provider.autoDispose<Duration>((ref) {
  final events = ref.watch(playEventsProvider).value ?? const [];
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  var ms = 0;
  for (final e in events) {
    if (!e.playedAt.isBefore(today)) ms += e.listenedMs;
  }
  return Duration(milliseconds: ms);
});

class AccountView extends ConsumerWidget {
  const AccountView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final nav = ref.read(appNavigationProvider.notifier);
    void back() {
      AppHaptics.light();
      nav.goBack();
    }

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop &&
            ref.read(appNavigationProvider).activeItem == NavItem.account) {
          nav.goBack();
        }
      },
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        child: SetupBackground(
          child: SafeArea(
            child: ListView(
              physics: const LooperScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(22, 12, 22, 140),
              children: [
                Row(
                  children: [
                    IconButton(
                      onPressed: back,
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).backButtonTooltip,
                      // Figma ships this arrow pointing up-right, rotated -135°.
                      icon: Transform.rotate(
                        angle: -2.356,
                        child: SvgPicture.asset(
                          SettingsIcons.arrow,
                          width: 12.6,
                          height: 12.6,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      l10n.account,
                      style: AppFonts.jostStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.32,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                const _ProfileCard(),
                const SizedBox(height: 17),
                SizedBox(
                  height: 128,
                  child: Row(
                    children: [
                      Expanded(
                        flex: 144,
                        child: _StatCard(
                          label: '${l10n.accountViewStats} >',
                          onTap: () => nav.setItem(NavItem.analyze),
                          child: const _TodayListening(),
                        ),
                      ),
                      const SizedBox(width: 15),
                      Expanded(
                        flex: 198,
                        child: _StatCard(
                          label: '${l10n.accountVersionAbout} >',
                          onTap: () => nav.showSettingsCategory(
                            id: 'about',
                            title: l10n.catAbout,
                          ),
                          child: Row(
                            children: [
                              Flexible(
                                child: FittedBox(
                                  child: Text(
                                    ref.watch(appVersionProvider).value ?? '',
                                    style: _big,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 18),
                              SvgPicture.asset(
                                SettingsIcons.forward,
                                width: 38,
                                height: 27,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 26),
                Padding(
                  padding: const EdgeInsets.only(left: 1, bottom: 12),
                  child: Text(
                    l10n.settingsGroupTitle,
                    style: AppFonts.jostStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.32,
                    ),
                  ),
                ),
                _NavRow(
                  svg: SettingsIcons.gear,
                  title: l10n.accountOpenSettings,
                  onTap: () => nav.setItem(NavItem.settings),
                ),
                const SizedBox(height: 12),
                _NavRow(
                  svg: SettingsIcons.userCircle,
                  title: l10n.accountSettings,
                  onTap: () => nav.showSettingsCategory(
                    id: 'account',
                    title: l10n.account,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final _big = AppFonts.jostStyle(
  color: Colors.white,
  fontSize: 40,
  fontWeight: FontWeight.bold,
  height: 1,
);
final _unit = AppFonts.jostStyle(
  color: Colors.white,
  fontSize: 20,
  fontWeight: FontWeight.bold,
  height: 1,
);
final _muted = AppFonts.jostStyle(
  color: Colors.white.withValues(alpha: 0.3),
  fontSize: 14,
  fontWeight: FontWeight.w500,
);

/// The Account profile card, in the spirit of Mochy Music's ProfileIdCard
/// (Kotlin/Compose, so nothing is copied — the idea is reimplemented):
/// an ID card with a circular photo, the name and a USR# card number,
/// that tilts in 3D under the finger and sways gently on its own.
///
/// What it does NOT do, same as Mochy's: it never moves to another place
/// on the screen — it tilts in place — and there is no gyroscope tilt,
/// because the app has no sensor dependency (sensors_plus is not in
/// pubspec) and adding one just for this was not worth the risk. There
/// is also no "joined at" date: no join date is stored anywhere, so none
/// is shown rather than inventing one.
///
/// Customisation (colour, style, animations) lives on the card itself:
/// the pencil opens the sheet below. The look is saved by
/// [ProfileCardStore] as JSON next to the profile photo.
class _ProfileCard extends ConsumerStatefulWidget {
  const _ProfileCard();

  @override
  ConsumerState<_ProfileCard> createState() => _ProfileCardState();
}

class _ProfileCardState extends ConsumerState<_ProfileCard>
    with TickerProviderStateMixin {
  var _style = ProfileCardStyle.defaults;
  late final AnimationController _swayController;
  late final AnimationController _shimmerController;
  late final AnimationController _springController;
  late final Listenable _animated;
  Animation<Offset>? _spring;
  var _tiltX = 0.0;
  var _tiltY = 0.0;
  var _pressed = false;

  @override
  void initState() {
    super.initState();
    _swayController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
    );
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    );
    _springController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _animated = Listenable.merge([
      _swayController,
      _shimmerController,
      _springController,
    ]);
    _loadStyle();
  }

  Future<void> _loadStyle() async {
    final style = await ProfileCardStore.load();
    if (!mounted) return;
    setState(() => _style = style);
    _syncAnimationControllers();
  }

  Future<void> _applyStyle(ProfileCardStyle style) async {
    setState(() => _style = style);
    _syncAnimationControllers();
    await ProfileCardStore.save(style);
  }

  /// The idle animations only run while they are switched on, so the card
  /// sits still (and costs nothing) when animations are off.
  void _syncAnimationControllers() {
    if (_style.animationsEnabled && _style.swayEnabled) {
      if (!_swayController.isAnimating) _swayController.repeat();
    } else {
      _swayController.stop();
    }
    if (_style.animationsEnabled && _style.shimmerEnabled) {
      if (!_shimmerController.isAnimating) _shimmerController.repeat();
    } else {
      _shimmerController.stop();
    }
  }

  @override
  void dispose() {
    _swayController.dispose();
    _shimmerController.dispose();
    _springController.dispose();
    super.dispose();
  }

  void _onDrag(DragUpdateDetails details) {
    if (!_style.animationsEnabled || !_style.tiltEnabled) return;
    if (_springController.isAnimating) _springController.stop();
    _spring = null;
    setState(() {
      _tiltY = (_tiltY + details.delta.dx * 0.005).clamp(-0.35, 0.35);
      _tiltX = (_tiltX - details.delta.dy * 0.005).clamp(-0.35, 0.35);
    });
  }

  /// Finger lifted: spring back to flat, overshooting a little like a
  /// real card settling (Mochy's dampingRatio 0.42, in spirit).
  void _endDrag() {
    if (_tiltX == 0 && _tiltY == 0) return;
    _spring = Tween<Offset>(
      begin: Offset(_tiltX, _tiltY),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _springController, curve: Curves.elasticOut),
    );
    _tiltX = 0;
    _tiltY = 0;
    _springController.forward(from: 0);
  }

  Future<void> _openCustomSheet() async {
    AppHaptics.light();
    final l10n = AppLocalizations.of(context)!;
    final nameController = TextEditingController(
      text: ref.read(settingsProvider).userName,
    );
    var draft = _style;

    Future<void> saveName() async {
      await ref
          .read(settingsProvider.notifier)
          .updateUserName(nameController.text);
      AppHaptics.light();
      FocusScope.of(context).unfocus();
    }

    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (innerContext, setSheetState) {
          void update(ProfileCardStyle next) {
            setSheetState(() => draft = next);
            unawaited(_applyStyle(next));
          }

          final accent = draft.accentColor;
          return AppBottomSheetContainer(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(innerContext).height * 0.85,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.profileCardCustomize,
                    style: AppFonts.jostStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      physics: const LooperScrollPhysics(),
                      padding: const EdgeInsets.only(bottom: 24),
                      children: [
                        // Name: same 24-character limit as the old dialog.
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: nameController,
                                maxLength: 24,
                                textCapitalization:
                                    TextCapitalization.words,
                                textInputAction: TextInputAction.done,
                                onSubmitted: (_) => saveName(),
                                decoration: InputDecoration(
                                  labelText: l10n.accountEditName,
                                  hintText: l10n.accountNameHint,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: l10n.save,
                              onPressed: saveName,
                              icon: const Icon(LucideIcons.check, size: 20),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _SheetLabel(l10n.profileCardColor),
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          children: [
                            for (final argb
                                in ProfileCardStyle.accentPresets)
                              _AccentDot(
                                color: Color(argb),
                                selected: draft.accent == argb,
                                onTap: () => update(
                                  draft.copyWith(accent: argb),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        _SheetLabel(l10n.profileCardStyle),
                        Row(
                          children: [
                            for (final kind
                                in ProfileCardStyleKind.values)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: _StyleChoice(
                                    label: switch (kind) {
                                      ProfileCardStyleKind.solid =>
                                        l10n.profileCardStyleSolid,
                                      ProfileCardStyleKind.gradient =>
                                        l10n.profileCardStyleGradient,
                                      ProfileCardStyleKind.glass =>
                                        l10n.profileCardStyleGlass,
                                    },
                                    selected: draft.kind == kind,
                                    accent: accent,
                                    onTap: () => update(
                                      draft.copyWith(kind: kind),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        _SheetLabel(l10n.profileCardAnimations),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(l10n.profileCardAnimations),
                          value: draft.animationsEnabled,
                          onChanged: (value) => update(
                            draft.copyWith(animationsEnabled: value),
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(l10n.profileCardAnimTilt),
                          value: draft.tiltEnabled,
                          onChanged: draft.animationsEnabled
                              ? (value) => update(
                                  draft.copyWith(tiltEnabled: value),
                                )
                              : null,
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(l10n.profileCardAnimSway),
                          value: draft.swayEnabled,
                          onChanged: draft.animationsEnabled
                              ? (value) => update(
                                  draft.copyWith(swayEnabled: value),
                                )
                              : null,
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(l10n.profileCardAnimShimmer),
                          value: draft.shimmerEnabled,
                          onChanged: draft.animationsEnabled
                              ? (value) => update(
                                  draft.copyWith(shimmerEnabled: value),
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    nameController.dispose();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final name = accountDisplayName(
      ref.watch(settingsProvider),
      l10n,
      ref.watch(isOnlineConnectedProvider)
          ? ref.watch(authProvider).session?.displayName
          : null,
    );
    final tag = '${l10n.accountLooperTag(name)} • ';
    final accent = _style.accentColor;
    final animationsOn = _style.animationsEnabled;

    return GestureDetector(
      onPanUpdate: _onDrag,
      onPanEnd: (_) => _endDrag(),
      onPanCancel: _endDrag,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedBuilder(
        animation: _animated,
        builder: (context, child) {
          var tiltX = _tiltX;
          var tiltY = _tiltY;
          if (_spring != null && _springController.isAnimating) {
            tiltX = _spring!.value.dx;
            tiltY = _spring!.value.dy;
          }
          if (animationsOn && _style.swayEnabled) {
            tiltX += math.sin(_swayController.value * 2 * math.pi) * 0.03;
            tiltY += math.cos(_swayController.value * 2 * math.pi) * 0.025;
          }
          return Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.001)
              ..rotateX(tiltX)
              ..rotateY(tiltY)
              ..scale(_pressed ? 0.97 : 1.0),
            child: child,
          );
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            height: 176,
            decoration: BoxDecoration(
              color: switch (_style.kind) {
                ProfileCardStyleKind.solid => kAccountCard,
                ProfileCardStyleKind.glass =>
                  Colors.white.withValues(alpha: 0.06),
                ProfileCardStyleKind.gradient => null,
              },
              gradient: _style.kind == ProfileCardStyleKind.gradient
                  ? LinearGradient(
                      colors: [
                        Color.lerp(accent, Colors.black, 0.55) ?? accent,
                        kAccountCard,
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    )
                  : null,
              border: _style.kind == ProfileCardStyleKind.glass
                  ? Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                    )
                  : null,
            ),
            child: Stack(
              children: [
                // Faint "Divora" watermark tiled behind the greeting.
                Positioned.fill(
                  child: OverflowBox(
                    maxWidth: 600,
                    maxHeight: 400,
                    child: Transform.rotate(
                      angle: -0.52,
                      child: Wrap(
                        spacing: 24,
                        runSpacing: 12,
                        children: [
                          for (var i = 0; i < 40; i++)
                            Text(
                              'Divora',
                              style: AppFonts.jostStyle(
                                color: Colors.white.withValues(alpha: 0.02),
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                // Animated sheen sweeping across the card.
                if (animationsOn && _style.shimmerEnabled)
                  Positioned.fill(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth;
                        return AnimatedBuilder(
                          animation: _shimmerController,
                          builder: (context, _) {
                            return Transform.translate(
                              offset: Offset(
                                (_shimmerController.value * 2 - 1) *
                                    (width + 200),
                                0,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  width: 120,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        Colors.white.withValues(alpha: 0),
                                        Colors.white.withValues(alpha: 0.09),
                                        Colors.white.withValues(alpha: 0),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 24,
                  child: Container(
                    color: accent,
                    alignment: Alignment.centerLeft,
                    // Always wider than the card, so it scrolls like a long
                    // player title (and holds still with reduced motion).
                    child: ScrollingText(
                      text: tag * 8,
                      style: GoogleFonts.pixelifySans(
                        color: Colors.black.withValues(alpha: 0.15),
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        letterSpacing: -0.28,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 22,
                  top: 22,
                  right: 12,
                  child: Row(
                    children: [
                      Semantics(
                        button: true,
                        label: l10n.accountPhoto,
                        child: GestureDetector(
                          onTap: () {
                            AppHaptics.light();
                            pickProfilePhoto(ref);
                          },
                          child: const ProfilePhoto(size: 64, radius: 32),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.accountHello,
                              style: AppFonts.jostStyle(
                                color: Colors.white.withValues(alpha: 0.2),
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                letterSpacing: -0.6,
                              ),
                            ),
                            Text(
                              '$name!',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppFonts.jostStyle(
                                color: Colors.white,
                                fontSize: 30,
                                fontWeight: FontWeight.bold,
                                letterSpacing: -0.6,
                                height: 1.1,
                              ),
                            ),
                            if (_style.cardNumber.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                'USR#${_style.cardNumber}',
                                style: AppFonts.jostStyle(
                                  color: accent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1.6,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.profileCardCustomize,
                        onPressed: _openCustomSheet,
                        icon: SvgPicture.asset(
                          SettingsIcons.edit,
                          width: 16,
                          height: 16,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetLabel extends StatelessWidget {
  const _SheetLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: AppFonts.jostStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Colors.white.withValues(alpha: 0.5),
        ),
      ),
    );
  }
}

class _AccentDot extends StatelessWidget {
  const _AccentDot({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isWhite = color == Colors.white;
    return GestureDetector(
      onTap: () {
        AppHaptics.light();
        onTap();
      },
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? Colors.white
                : Colors.white.withValues(alpha: 0.25),
            width: selected ? 2.5 : 1,
          ),
        ),
        child: selected
            ? Icon(
                LucideIcons.check,
                size: 20,
                color: isWhite ? Colors.black : Colors.white,
              )
            : null,
      ),
    );
  }
}

class _StyleChoice extends StatelessWidget {
  const _StyleChoice({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        AppHaptics.light();
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: 0.18)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? accent
                : Colors.white.withValues(alpha: 0.12),
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppFonts.jostStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _TodayListening extends ConsumerWidget {
  const _TodayListening();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final d = ref.watch(_todayListenedProvider);
    return Semantics(
      label: l10n.accountTodayListening,
      child: FittedBox(
        alignment: Alignment.centerLeft,
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(text: '${d.inHours}', style: _big),
              TextSpan(text: 'h ', style: _unit),
              TextSpan(text: '${d.inMinutes % 60}', style: _big),
              TextSpan(text: 'm', style: _unit),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.onTap,
    required this.child,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kAccountCard,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          AppHaptics.light();
          onTap();
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _muted,
              ),
            ),
            Divider(height: 1, color: Colors.white.withValues(alpha: 0.05)),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Align(alignment: Alignment.centerLeft, child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({required this.svg, required this.title, required this.onTap});

  final String svg;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kAccountCard,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          AppHaptics.light();
          onTap();
        },
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              const SizedBox(width: 18),
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppFonts.jostStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.32,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SvgPicture.asset(
                      SettingsIcons.chevron,
                      width: 5,
                      height: 10,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Center(
                  child: SvgPicture.asset(svg, width: 17, height: 17),
                ),
              ),
              const SizedBox(width: 16),
            ],
          ),
        ),
      ),
    );
  }
}
