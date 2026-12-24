import 'package:material_ui/material_ui.dart';

bool stillMotion(BuildContext c) => MediaQuery.disableAnimationsOf(c);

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
