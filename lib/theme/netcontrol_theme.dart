import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

const String netControlSettingsBoxName = 'netcontrol_settings';

ThemeMode _initialThemeMode = ThemeMode.dark;

final themeModeProvider = StateProvider<ThemeMode>((ref) => _initialThemeMode);

Future<void> initializeNetControlTheme() async {
  final settings = await Hive.openBox<dynamic>(netControlSettingsBoxName);
  final savedMode = settings.get(0, defaultValue: 'dark');
  _initialThemeMode = savedMode == 'light' ? ThemeMode.light : ThemeMode.dark;
}

@immutable
class NetControlColors extends ThemeExtension<NetControlColors> {
  final Color background;
  final Color surface;
  final Color surfaceAlt;
  final Color border;
  final Color text;
  final Color muted;
  final Color accent;
  final Color danger;
  final Color blue;
  final Color orange;
  final Color input;
  final Color heroStart;
  final Color heroEnd;
  final Color buttonText;

  const NetControlColors({
    required this.background,
    required this.surface,
    required this.surfaceAlt,
    required this.border,
    required this.text,
    required this.muted,
    required this.accent,
    required this.danger,
    required this.blue,
    required this.orange,
    required this.input,
    required this.heroStart,
    required this.heroEnd,
    required this.buttonText,
  });

  static const dark = NetControlColors(
    background: Color(0xFF090B0A),
    surface: Color(0xFF141816),
    surfaceAlt: Color(0xFF1B211E),
    border: Color(0xFF28312C),
    text: Color(0xFFF4F7F4),
    muted: Color(0xFF929D96),
    accent: Color(0xFFC8FF35),
    danger: Color(0xFFFF5C62),
    blue: Color(0xFF71B7FF),
    orange: Color(0xFFFFB454),
    input: Color(0xFF090C0A),
    heroStart: Color(0xFF1C3024),
    heroEnd: Color(0xFF111A14),
    buttonText: Color(0xFF10150D),
  );

  static const light = NetControlColors(
    background: Color(0xFFF4F7F2),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFE9EFE7),
    border: Color(0xFFD7E0D5),
    text: Color(0xFF17231A),
    muted: Color(0xFF647166),
    accent: Color(0xFF557A19),
    danger: Color(0xFFC43D43),
    blue: Color(0xFF246DA5),
    orange: Color(0xFF945600),
    input: Color(0xFFFFFFFF),
    heroStart: Color(0xFFE4EFDF),
    heroEnd: Color(0xFFF7FAF5),
    buttonText: Color(0xFFFFFFFF),
  );

  @override
  NetControlColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceAlt,
    Color? border,
    Color? text,
    Color? muted,
    Color? accent,
    Color? danger,
    Color? blue,
    Color? orange,
    Color? input,
    Color? heroStart,
    Color? heroEnd,
    Color? buttonText,
  }) {
    return NetControlColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceAlt: surfaceAlt ?? this.surfaceAlt,
      border: border ?? this.border,
      text: text ?? this.text,
      muted: muted ?? this.muted,
      accent: accent ?? this.accent,
      danger: danger ?? this.danger,
      blue: blue ?? this.blue,
      orange: orange ?? this.orange,
      input: input ?? this.input,
      heroStart: heroStart ?? this.heroStart,
      heroEnd: heroEnd ?? this.heroEnd,
      buttonText: buttonText ?? this.buttonText,
    );
  }

  @override
  NetControlColors lerp(
    covariant ThemeExtension<NetControlColors>? other,
    double t,
  ) {
    if (other is! NetControlColors) return this;
    return NetControlColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceAlt: Color.lerp(surfaceAlt, other.surfaceAlt, t)!,
      border: Color.lerp(border, other.border, t)!,
      text: Color.lerp(text, other.text, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      blue: Color.lerp(blue, other.blue, t)!,
      orange: Color.lerp(orange, other.orange, t)!,
      input: Color.lerp(input, other.input, t)!,
      heroStart: Color.lerp(heroStart, other.heroStart, t)!,
      heroEnd: Color.lerp(heroEnd, other.heroEnd, t)!,
      buttonText: Color.lerp(buttonText, other.buttonText, t)!,
    );
  }
}

extension NetControlPaletteContext on BuildContext {
  NetControlColors get netColors =>
      Theme.of(this).extension<NetControlColors>() ?? NetControlColors.dark;
}

class NetControlTheme {
  static ThemeData get dark => _build(NetControlColors.dark, Brightness.dark);
  static ThemeData get light =>
      _build(NetControlColors.light, Brightness.light);

  static ThemeData _build(NetControlColors colors, Brightness brightness) {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: colors.accent,
          brightness: brightness,
        ).copyWith(
          primary: colors.accent,
          onPrimary: colors.buttonText,
          surface: colors.surface,
          onSurface: colors.text,
          error: colors.danger,
          onError: Colors.white,
        );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: colors.background,
      dividerColor: colors.border,
      extensions: <ThemeExtension<dynamic>>[colors],
      textTheme: ThemeData(brightness: brightness).textTheme
          .apply(bodyColor: colors.text, displayColor: colors.text),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.background,
        foregroundColor: colors.text,
        surfaceTintColor: Colors.transparent,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.input,
        hintStyle: TextStyle(color: colors.muted),
        prefixIconColor: colors.muted,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.accent, width: 1.4),
        ),
      ),
    );
  }
}

class ThemeModeToggle extends ConsumerWidget {
  const ThemeModeToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    final isDark = mode == ThemeMode.dark;
    return IconButton(
      tooltip: isDark ? 'Passer au thème clair' : 'Passer au thème sombre',
      onPressed: () {
        final nextMode = isDark ? ThemeMode.light : ThemeMode.dark;
        ref.read(themeModeProvider.notifier).state = nextMode;
        final value = nextMode == ThemeMode.light ? 'light' : 'dark';
        unawaited(Hive.box<dynamic>(netControlSettingsBoxName).put(0, value));
      },
      icon: Icon(
        isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        color: context.netColors.text,
      ),
    );
  }
}
