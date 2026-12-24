import 'dart:math';

import 'package:material_ui/material_ui.dart';

bool stillMotion(BuildContext c) => MediaQuery.disableAnimationsOf(c);

/// Rings that travel outward when sending and inward when receiving.
class SignalRings extends StatefulWidget {
  const SignalRings({
    required this.color,
    required this.outward,
    this.innerRadius = 40,
    this.period = const Duration(seconds: 4),
    this.fromRight,
    this.reach,
    super.key,
  });
  final Color color;
  final bool outward;
  final double innerRadius;
  final Duration period;

  /// Distance of the centre from the right edge; centred when null.
  final double? fromRight;

  /// Largest ring; fills the space when null.
  final double? reach;

  @override
  State<SignalRings> createState() => _SignalRingsState();
}

class _SignalRingsState extends State<SignalRings>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: widget.period);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (stillMotion(context)) {
      _c
        ..stop()
        ..value = .5;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(size: Size.infinite, painter: _RingPainter(_c, widget)),
  );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.t, this.w) : super(repaint: t);
  final Animation<double> t;
  final SignalRings w;
  static const _count = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final right = w.fromRight;
    final c = Offset(
      right == null ? size.width / 2 : size.width - right,
      size.height / 2,
    );
    final outer = w.reach ?? max(size.width, size.height) * .62;
    for (var i = 0; i < _count; i++) {
      final phase = (t.value + i / _count) % 1;
      final at = w.outward ? phase : 1 - phase;
      canvas.drawCircle(
        c,
        w.innerRadius + (outer - w.innerRadius) * at,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 + 10 * (1 - at)
          // Fades in at the start and out at the end, so nothing pops.
          ..color = w.color.withValues(
            alpha: .38 * sin(pi * phase) * (w.reach == null ? 1 : 1 - at),
          ),
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.w != w;
}

/// The tapped panel grows until it is the next screen.
class RevealRoute<T> extends PageRouteBuilder<T> {
  RevealRoute(Offset origin, WidgetBuilder builder)
    : super(
        transitionDuration: const Duration(milliseconds: 520),
        reverseTransitionDuration: const Duration(milliseconds: 360),
        pageBuilder: (context, _, _) => builder(context),
        transitionsBuilder: (context, animation, _, child) {
          if (stillMotion(context)) {
            return FadeTransition(opacity: animation, child: child);
          }
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeInOutCubic,
          );
          return ClipPath(
            clipper: _CircleClipper(curved, origin),
            child: child,
          );
        },
      );
}

class _CircleClipper extends CustomClipper<Path> {
  _CircleClipper(this.t, this.origin) : super(reclip: t);
  final Animation<double> t;
  final Offset origin;

  @override
  Path getClip(Size s) {
    final far = Offset(
      max(origin.dx, s.width - origin.dx),
      max(origin.dy, s.height - origin.dy),
    ).distance;
    return Path()
      ..addOval(Rect.fromCircle(center: origin, radius: far * t.value));
  }

  @override
  bool shouldReclip(_CircleClipper old) => old.origin != origin;
}

/// Lets a new message or file open its own space and settle in.
class Arrive extends StatefulWidget {
  const Arrive({
    required this.child,
    this.animate = true,
    this.fromRight = false,
    super.key,
  });
  final Widget child;
  final bool animate, fromRight;
  @override
  State<Arrive> createState() => _ArriveState();
}

class _ArriveState extends State<Arrive> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    value: widget.animate ? 0 : 1,
  );
  late final _curve = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
  late final _pop = CurvedAnimation(parent: _c, curve: Curves.easeOutBack);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (stillMotion(context)) {
      _c.value = 1;
    } else if (!_c.isCompleted) {
      _c.forward();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _pop.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    sizeFactor: _curve,
    child: ScaleTransition(
      scale: _pop,
      alignment: widget.fromRight
          ? Alignment.bottomRight
          : Alignment.bottomLeft,
      child: widget.child,
    ),
  );
}
