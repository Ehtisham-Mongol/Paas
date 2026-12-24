import 'package:material_ui/material_ui.dart';

/// Peacock for the app itself, marigold only for things that are moving.
class Palette {
  static const peacock = Color(0xFF00695F);
  static const peacockLight = Color(0xFF6FD6C6);
  static const marigold = Color(0xFFF2B21B);
  static const ink = Color(0xFF2B1D00);
  static const marigoldDeep = Color(0xFF7A5200);
}

/// Colour that fills a file card as it transfers.
Color progressFill(BuildContext c) => Theme.of(c).brightness == Brightness.dark
    ? Palette.marigoldDeep
    : Palette.marigold.withValues(alpha: .45);

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: Palette.peacock,
    brightness: brightness,
    primary: dark ? Palette.peacockLight : Palette.peacock,
    surface: dark ? const Color(0xFF11211E) : const Color(0xFFF4F8F6),
  );
  return ThemeData(
    colorScheme: scheme,
    fontFamily: 'FamiljenGrotesk',
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
    ),
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
  );
}

String sizeText(num bytes) {
  if (bytes < 1024) return '${bytes.round()} B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1024, i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${units[i]}';
}

String timeLeftText(int bytes, double speed) {
  if (speed <= 0) return '';
  final s = (bytes / speed).ceil();
  if (s < 60) return '$s sec left';
  if (s < 3600) return '${(s / 60).ceil()} min left';
  return '${s ~/ 3600} hr ${(s % 3600) ~/ 60} min left';
}

String clockText(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
