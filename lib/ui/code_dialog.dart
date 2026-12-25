import 'package:material_ui/material_ui.dart';

import '../app_controller.dart';
import 'logo.dart';
import 'motion.dart';

/// Covers the app while both people compare the pairing code.
class CodeOverlay extends StatelessWidget {
  const CodeOverlay(this.request, {super.key});
  final CodeRequest request;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final digits = text.displayLarge?.copyWith(
      fontWeight: FontWeight.w700,
      color: Theme.of(context).colorScheme.primary,
    );
    return BlockSemantics(
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const LinkMark(Nearness.close, height: 72),
                          const SizedBox(height: 28),
                          Text(
                            'Does ${request.peerName} show the same code?',
                            style: text.headlineSmall,
                          ),
                          const SizedBox(height: 28),
                          Semantics(
                            label: request.code.split('').join(' '),
                            excludeSemantics: true,
                            child: FittedBox(
                              child: Row(
                                children: [
                                  for (final (n, d)
                                      in request.code.characters.indexed)
                                    Padding(
                                      padding: EdgeInsets.only(
                                        right: n == 2 ? 28 : 6,
                                      ),
                                      child: _Digit(d, n, digits),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: () => request.answer(true),
                  child: const Text('Yes, the codes match'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => request.answer(false),
                  child: const Text('No, do not connect'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Digits land one after another, so people read them in order.
class _Digit extends StatelessWidget {
  const _Digit(this.digit, this.index, this.style);
  final String digit;
  final int index;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: stillMotion(context) ? 1 : 0, end: 1),
    duration: Duration(milliseconds: 350 + index * 90),
    curve: Interval(
      index * 90 / (350 + index * 90),
      1,
      curve: Curves.easeOutBack,
    ),
    builder: (_, v, child) => Transform.translate(
      offset: Offset(0, 40 * (1 - v)),
      child: Opacity(opacity: v.clamp(0, 1), child: child),
    ),
    child: Text(digit, style: style),
  );
}
