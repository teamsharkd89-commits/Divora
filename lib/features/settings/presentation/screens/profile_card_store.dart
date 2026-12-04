import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The look of the Account profile card: accent colour, card style and
/// which animations run. Colours are stored as ARGB ints so the JSON file
/// stays plain data.
enum ProfileCardStyleKind { solid, gradient, glass }

class ProfileCardStyle {
  const ProfileCardStyle({
    required this.accent,
    required this.kind,
    required this.animationsEnabled,
    required this.tiltEnabled,
    required this.swayEnabled,
    required this.shimmerEnabled,
    required this.cardNumber,
  });

  /// Accent presets offered on the card (ARGB). Lime first: the Divora
  /// accent the card shipped with.
  static const List<int> accentPresets = <int>[
    0xFFC0E200, // lime
    0xFFE5484D, // red
    0xFF3E9BFF, // blue
    0xFF9B5CFF, // purple
    0xFFFF8A00, // orange
    0xFFFFFFFF, // white
  ];

  static const ProfileCardStyle defaults = ProfileCardStyle(
    accent: 0xFFC0E200,
    kind: ProfileCardStyleKind.solid,
    animationsEnabled: true,
    tiltEnabled: true,
    swayEnabled: true,
    shimmerEnabled: true,
    cardNumber: '',
  );

  final int accent;
  final ProfileCardStyleKind kind;
  final bool animationsEnabled;
  final bool tiltEnabled;
  final bool swayEnabled;
  final bool shimmerEnabled;

  /// 11-digit card number, generated once and kept forever (in the spirit
  /// of Mochy Music's PROFILE USR# number). Empty until first load
  /// generates one.
  final String cardNumber;

  Color get accentColor => Color(accent);

  ProfileCardStyle copyWith({
    int? accent,
    ProfileCardStyleKind? kind,
    bool? animationsEnabled,
    bool? tiltEnabled,
    bool? swayEnabled,
    bool? shimmerEnabled,
    String? cardNumber,
  }) {
    return ProfileCardStyle(
      accent: accent ?? this.accent,
      kind: kind ?? this.kind,
      animationsEnabled: animationsEnabled ?? this.animationsEnabled,
      tiltEnabled: tiltEnabled ?? this.tiltEnabled,
      swayEnabled: swayEnabled ?? this.swayEnabled,
      shimmerEnabled: shimmerEnabled ?? this.shimmerEnabled,
      cardNumber: cardNumber ?? this.cardNumber,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'accent': accent,
      'kind': kind.name,
      'animations': animationsEnabled,
      'tilt': tiltEnabled,
      'sway': swayEnabled,
      'shimmer': shimmerEnabled,
      'number': cardNumber,
    };
  }

  factory ProfileCardStyle.fromJson(Map<String, dynamic> json) {
    final accent = json['accent'];
    final kindName = json['kind'];
    final kind = ProfileCardStyleKind.values.where(
      (k) => k.name == kindName,
    );
    bool flag(String key, bool fallback) {
      final value = json[key];
      return value is bool ? value : fallback;
    }

    final number = json['number'];
    return ProfileCardStyle(
      accent: accent is int && ProfileCardStyle.accentPresets.contains(accent)
          ? accent
          : ProfileCardStyle.defaults.accent,
      kind: kind.isNotEmpty ? kind.first : ProfileCardStyleKind.solid,
      animationsEnabled: flag(
        'animations',
        ProfileCardStyle.defaults.animationsEnabled,
      ),
      tiltEnabled: flag('tilt', ProfileCardStyle.defaults.tiltEnabled),
      swayEnabled: flag('sway', ProfileCardStyle.defaults.swayEnabled),
      shimmerEnabled: flag(
        'shimmer',
        ProfileCardStyle.defaults.shimmerEnabled,
      ),
      cardNumber: number is String && RegExp(r'^\d{11}$').hasMatch(number)
          ? number
          : '',
    );
  }
}

/// Loads and saves the card look as one small JSON file next to the
/// profile photo (app support/profile/card.json).
///
/// Deliberately NOT new fields on the Isar AppSettings object: the
/// release workflow never runs build_runner, so generated Isar code for
/// new fields would not exist and the values would not persist. A plain
/// JSON file next to the photo (which already lives here) needs no code
/// generation and no new dependency. Best-effort throughout: a bad or
/// missing file just means the default look.
abstract final class ProfileCardStore {
  static Future<ProfileCardStyle> load() async {
    try {
      final file = await _file();
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map<String, dynamic>) {
          var style = ProfileCardStyle.fromJson(raw);
          if (style.cardNumber.isEmpty) {
            style = style.copyWith(cardNumber: _newCardNumber());
            await save(style);
          }
          return style;
        }
      }
    } catch (_) {}
    final style = ProfileCardStyle.defaults.copyWith(
      cardNumber: _newCardNumber(),
    );
    await save(style);
    return style;
  }

  static Future<void> save(ProfileCardStyle style) async {
    try {
      final file = await _file();
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(style.toJson()));
    } catch (_) {}
  }

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'profile', 'card.json'));
  }

  /// One 11-digit number, first digit never zero.
  static String _newCardNumber() {
    final random = Random.secure();
    final digits = StringBuffer('${random.nextInt(9) + 1}');
    for (var i = 1; i < 11; i++) {
      digits.write(random.nextInt(10));
    }
    return digits.toString();
  }
}
