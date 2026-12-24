import 'package:material_ui/material_ui.dart';

/// Blue is this phone, mint is the other one, and lemon is where they meet:
/// a live connection, moving files, something new.
class PaasColors extends ThemeExtension<PaasColors> {
  const PaasColors({
    required this.me,
    required this.onMe,
    required this.meTrack,
    required this.them,
    required this.onThem,
    required this.themTrack,
    required this.ground,
    required this.muted,
    required this.line,
  });
  final Color me, onMe, meTrack, them, onThem, themTrack, ground, muted, line;

  static const lemon = Color(0xFFFFE45C), onLemon = Color(0xFF3B3200);
  static const blue = Color(0xFF2F49D1), mint = Color(0xFF7FD1B9);

  static const light = PaasColors(
    me: blue,
    onMe: Colors.white,
    meTrack: Color(0xFF5E74E0),
    them: Color(0xFFD5F0E7),
    onThem: Color(0xFF0E3B2E),
    themTrack: Color(0xFFA9DCCB),
    ground: Color(0xFFEEF1FB),
    muted: Color(0xFF59607F),
    line: Color(0xFFCBD1E6),
  );
  static const dark = PaasColors(
    me: Color(0xFF3B54DC),
    onMe: Colors.white,
    meTrack: Color(0xFF6A7EEB),
    them: Color(0xFF1F4A3F),
    onThem: Color(0xFFD5F0E7),
    themTrack: Color(0xFF3A6E60),
    ground: Color(0xFF20264A),
    muted: Color(0xFFB4BBDB),
    line: Color(0xFF3D4570),
  );

  static PaasColors of(BuildContext c) =>
      Theme.of(c).extension<PaasColors>() ??
      (Theme.of(c).brightness == Brightness.dark ? dark : light);

  @override
  PaasColors copyWith() => this;

  @override
  PaasColors lerp(PaasColors? other, double t) =>
      other == null || t < .5 ? this : other;
}

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final c = dark ? PaasColors.dark : PaasColors.light;
  final text = dark ? const Color(0xFFEFF1FC) : const Color(0xFF171C3A);
  final surface = dark ? const Color(0xFF14172A) : Colors.white;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: PaasColors.blue,
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xFFA9B6FF) : PaasColors.blue,
        onPrimary: dark ? const Color(0xFF14172A) : Colors.white,
        surface: surface,
        onSurface: text,
        onSurfaceVariant: c.muted,
        surfaceContainerHighest: c.ground,
        surfaceContainerHigh: dark ? const Color(0xFF1B2040) : Colors.white,
        surfaceContainer: dark ? const Color(0xFF1B2040) : Colors.white,
        surfaceContainerLow: dark ? const Color(0xFF1B2040) : Colors.white,
        outlineVariant: c.line,
        error: dark ? const Color(0xFFFFB3B8) : const Color(0xFFA3203A),
      );
  final base = ThemeData(
    colorScheme: scheme,
    fontFamily: 'FamiljenGrotesk',
    extensions: [c],
  );
  return base.copyWith(
    scaffoldBackgroundColor: surface,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.me,
        foregroundColor: c.onMe,
        minimumSize: const Size(64, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: c.ground,
      hintStyle: TextStyle(color: c.muted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide.none,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: c.line),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    appBarTheme: AppBarTheme(
      backgroundColor: surface,
      foregroundColor: text,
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

/// Whole days between two moments, by the calendar.
int daysBetween(DateTime a, DateTime b) => DateTime.utc(
  b.year,
  b.month,
  b.day,
).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String dayText(DateTime t, [DateTime? today]) {
  final days = daysBetween(t, today ?? DateTime.now());
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days > 1 && days < 7) return _weekdays[t.weekday - 1];
  return '${t.day}/${t.month}/${t.year}';
}
