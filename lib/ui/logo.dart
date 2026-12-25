import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import 'motion.dart';
import 'theme.dart';

/// How close two phones are.
enum Nearness { apart, close, together }

Nearness nearnessOf(LinkState s) => switch (s) {
  LinkState.idle => Nearness.apart,
  LinkState.connecting || LinkState.reconnecting => Nearness.close,
  LinkState.connected => Nearness.together,
};

/// Two phones that slide together as they connect. Overlapping, they are
/// the logo.
class LinkMark extends StatefulWidget {
  const LinkMark(
    this.nearness, {
    this.height = 40,
    this.letter,
    this.searching = false,
    super.key,
  });
  final Nearness nearness;
  final double height;

  /// First letter of the other person's name.
  final String? letter;

  /// Sways while looking for phones.
  final bool searching;
  @override
  State<LinkMark> createState() => _LinkMarkState();
}

class _LinkMarkState extends State<LinkMark>
    with SingleTickerProviderStateMixin {
  late final _sway = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  void _pace() {
    if (widget.searching && !stillMotion(context)) {
      if (!_sway.isAnimating) _sway.repeat(reverse: true);
    } else {
      _sway
        ..stop()
        ..value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pace();
  }

  @override
  void didUpdateWidget(LinkMark old) {
    super.didUpdateWidget(old);
    _pace();
  }

  @override
  void dispose() {
    _sway.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: widget.nearness.index / 2),
      duration: stillMotion(context)
          ? Duration.zero
          : const Duration(milliseconds: 520),
      curve: Curves.easeOutBack,
      builder: (context, v, _) => CustomPaint(
        size: Size(widget.height * 1.62, widget.height),
        painter: _MarkPainter(
          v,
          CurvedAnimation(parent: _sway, curve: Curves.easeInOut),
          widget.letter,
          PaasColors.of(context),
          DefaultTextStyle.of(context).style.fontFamily,
        ),
      ),
    ),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.near, this.sway, this.letter, this.colors, this.font)
    : super(repaint: sway);
  final double near;
  final Animation<double> sway;
  final String? letter;
  final PaasColors colors;
  final String? font;

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height, w = h * .63, r = Radius.circular(h * .22);
    // The space between them; negative once they overlap.
    final gap = near < .5
        ? lerpDouble(h * .34, h * .06, near * 2)! - sway.value * h * .22
        : lerpDouble(h * .06, -h * .2, near * 2 - 1)!;
    final left = (size.width - w * 2 - gap) / 2;
    final mine = RRect.fromLTRBR(left, 0, left + w, h, r);
    final x = left + w + gap;
    final other = RRect.fromLTRBR(x, 0, x + w, h, r);
    canvas.drawRRect(mine, Paint()..color = colors.me);
    if (near < .25) {
      final stroke = h * .045;
      canvas.drawRRect(
        other.deflate(stroke / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = colors.muted,
      );
    } else {
      canvas.drawRRect(other, Paint()..color = PaasColors.mint);
    }
    if (gap < 0) {
      canvas.drawRRect(
        RRect.fromLTRBR(
          x,
          h * .08,
          x - gap,
          h * .92,
          Radius.circular(-gap / 2),
        ),
        Paint()..color = PaasColors.lemon,
      );
    }
    if (letter case final l?) {
      final text = TextPainter(
        text: TextSpan(
          text: l,
          style: TextStyle(
            fontFamily: font,
            fontSize: h * .36,
            fontWeight: FontWeight.w600,
            color: near < .25 ? colors.muted : PaasColors.light.onThem,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final middle = x + w / 2 + (gap < 0 ? -gap / 2 : 0);
      text.paint(
        canvas,
        Offset(middle - text.width / 2, (h - text.height) / 2),
      );
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.near != near || old.letter != letter || old.colors != colors;
}

String initial(String name) =>
    name.isEmpty ? '?' : name.characters.first.toUpperCase();

/// Somebody else's phone, in lists.
class PhoneShape extends StatelessWidget {
  const PhoneShape(
    this.name, {
    this.live = false,
    this.outlined = false,
    this.icon,
    this.height = 48,
    super.key,
  });
  final String name;
  final bool live, outlined;
  final IconData? icon;
  final double height;
  @override
  Widget build(BuildContext context) {
    final c = PaasColors.of(context);
    final ink = live
        ? PaasColors.light.onThem
        : Theme.of(context).colorScheme.onSurface;
    return ExcludeSemantics(
      child: Container(
        width: height * .72,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: live
              ? PaasColors.mint
              : outlined
              ? Theme.of(context).colorScheme.surface
              : c.ground,
          border: outlined && !live
              ? Border.all(color: c.muted, width: 1.5)
              : null,
          borderRadius: BorderRadius.circular(height * .24),
        ),
        child: icon != null
            ? Icon(icon, size: height * .42, color: ink)
            : Text(
                initial(name),
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: height * .36,
                  fontWeight: FontWeight.w600,
                  color: ink,
                ),
              ),
      ),
    );
  }
}
