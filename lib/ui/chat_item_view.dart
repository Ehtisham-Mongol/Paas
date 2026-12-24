import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/history.dart';
import 'theme.dart';

class ItemActions {
  const ItemActions({
    required this.open,
    required this.togglePause,
    required this.cancel,
    required this.retry,
    required this.thumbnail,
    this.menu,
    this.jump,
  });
  final void Function(ChatItem) open, togglePause, cancel, retry;
  final Future<Uint8List?> Function(String source) thumbnail;

  /// Opens the actions of a message that was pressed there.
  final void Function(ChatItem, Offset)? menu;

  /// Goes to the message with this id.
  final void Function(String id)? jump;
}

/// Waiting, sent, delivered or seen.
class Ticks extends StatelessWidget {
  const Ticks(this.item, {required this.color, required this.seen, super.key});
  final ChatItem item;
  final Color color, seen;
  @override
  Widget build(BuildContext context) {
    final done = item.state == ItemState.done;
    final (icon, label) = switch (item) {
      _ when done && item.seen => (Icons.done_all, 'Seen'),
      _ when done => (Icons.done_all, 'Delivered'),
      ChatItem(state: ItemState.failed) => (Icons.error_outline, 'Not sent'),
      ChatItem(state: ItemState.cancelled) => (Icons.block, 'Cancelled'),
      ChatItem(sent: true) => (Icons.done, 'Sent'),
      _ => (Icons.schedule, 'Waiting'),
    };
    return Icon(
      icon,
      size: 16,
      color: done && item.seen ? seen : color,
      semanticLabel: label,
    );
  }
}

class TransferBar extends StatelessWidget {
  const TransferBar(
    this.fraction, {
    required this.color,
    required this.track,
    super.key,
  });
  final double fraction;
  final Color color, track;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(3),
    child: SizedBox(
      height: 6,
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: track)),
          TweenAnimationBuilder<double>(
            tween: Tween(end: fraction.clamp(0.0, 1.0)),
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeOut,
            builder: (context, v, _) => FractionallySizedBox(
              widthFactor: v,
              heightFactor: 1,
              child: ColoredBox(color: color),
            ),
          ),
        ],
      ),
    ),
  );
}

class ChatItemView extends StatelessWidget {
  const ChatItemView(
    this.item,
    this.actions, {
    this.playing = false,
    this.marked = false,
    this.quoteFrom,
    super.key,
  });
  final ChatItem item;
  final ItemActions actions;
  final bool playing;

  /// Shown for a moment after a jump to it.
  final bool marked;

  /// Whose message is quoted.
  final String? quoteFrom;

  @override
  Widget build(BuildContext context) {
    final c = PaasColors.of(context);
    final width = MediaQuery.sizeOf(context).width * .8;
    final ink = item.mine ? c.onMe : c.onThem;
    final menu = actions.menu;
    return Align(
      alignment: item.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Semantics(
        onLongPressHint: menu == null ? null : 'Message actions',
        child: GestureDetector(
          onLongPressStart: menu == null
              ? null
              : (d) => menu(item, d.globalPosition),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 12),
            constraints: BoxConstraints(maxWidth: width > 460 ? 460 : width),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: item.mine ? c.me : c.them,
              borderRadius: BorderRadius.circular(18).copyWith(
                bottomRight: item.mine ? const Radius.circular(5) : null,
                bottomLeft: item.mine ? null : const Radius.circular(5),
              ),
            ),
            foregroundDecoration: BoxDecoration(
              border: Border.all(
                color: marked ? PaasColors.lemon : Colors.transparent,
                width: 3,
              ),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: IconTheme.merge(
                data: IconThemeData(color: ink),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: ink),
                  child: item.isFile ? _file(context, ink) : _text(ink),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _text(Color ink) => Padding(
    padding: const EdgeInsets.fromLTRB(13, 9, 13, 7),
    child: IntrinsicWidth(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (item.quote case final q?)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: InkWell(
                onTap: item.replyTo == null
                    ? null
                    : () => actions.jump?.call(item.replyTo!),
                child: Quote(
                  from: quoteFrom,
                  text: q,
                  line: item.mine ? PaasColors.lemon : PaasColors.blue,
                ),
              ),
            ),
          Text(item.text),
          Align(alignment: Alignment.centerRight, child: _stamp(ink)),
        ],
      ),
    ),
  );

  Widget _stamp(Color ink) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(clockText(item.time), style: TextStyle(fontSize: 11, color: ink)),
      if (item.mine) ...[
        const SizedBox(width: 4),
        Ticks(item, color: ink, seen: PaasColors.lemon),
      ],
    ],
  );

  String get _status {
    final progress = '${sizeText(item.bytes)} of ${sizeText(item.size)}';
    return switch (item.state) {
      ItemState.waiting =>
        item.bytes > 0
            ? '$progress, waiting'
            : '${sizeText(item.size)}, waiting',
      ItemState.paused => '$progress, paused',
      ItemState.done => sizeText(item.size),
      ItemState.failed => item.error ?? 'Not sent',
      ItemState.cancelled => 'Cancelled',
      ItemState.active when item.bytes >= item.size => 'Checking the file',
      ItemState.active when item.speed <= 0 => progress,
      ItemState.active =>
        '$progress\n${sizeText(item.speed)}/s, ${timeLeftText(item.size - item.bytes, item.speed)}',
    };
  }

  Widget _file(BuildContext context, Color ink) {
    final c = PaasColors.of(context);
    final done = item.state == ItemState.done;
    final failed = item.state == ItemState.failed;
    final canOpen = item.source != null && (done || item.mine);
    final picture =
        (item.kind == ItemKind.image || item.kind == ItemKind.video) && canOpen;
    return InkWell(
      onTap: canOpen ? () => actions.open(item) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (picture) _Thumbnail(item.source!, actions.thumbnail, item.kind),
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 8, 4, 8),
            child: Row(
              children: [
                Icon(switch (item.kind) {
                  ItemKind.voice => playing ? Icons.stop : Icons.play_arrow,
                  ItemKind.image => Icons.image_outlined,
                  ItemKind.video => Icons.movie_outlined,
                  _ => Icons.insert_drive_file_outlined,
                }),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.kind == ItemKind.voice
                            ? 'Voice message'
                            : item.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (item.isOpen && item.size > 0) ...[
                        const SizedBox(height: 7),
                        TransferBar(
                          item.bytes / item.size,
                          color: item.mine ? PaasColors.lemon : c.onThem,
                          track: item.mine ? c.meTrack : c.themTrack,
                        ),
                        const SizedBox(height: 5),
                      ],
                      Text(
                        _status,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: ink,
                          fontWeight: failed ? FontWeight.w600 : null,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                if (item.isOpen) ...[
                  IconButton(
                    color: ink,
                    tooltip: item.state == ItemState.paused
                        ? 'Resume'
                        : 'Pause',
                    icon: Icon(
                      item.state == ItemState.paused
                          ? Icons.play_arrow
                          : Icons.pause,
                    ),
                    onPressed: () => actions.togglePause(item),
                  ),
                  IconButton(
                    color: ink,
                    tooltip: 'Cancel',
                    icon: const Icon(Icons.close),
                    onPressed: () => actions.cancel(item),
                  ),
                ] else if (item.mine && !done)
                  IconButton(
                    color: ink,
                    tooltip: 'Send again',
                    icon: const Icon(Icons.refresh),
                    onPressed: () => actions.retry(item),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(left: 6, right: 9),
                    child: _stamp(ink),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The start of an answered message, beside a coloured line.
class Quote extends StatelessWidget {
  const Quote({required this.text, required this.line, this.from, super.key});
  final String text;
  final String? from;
  final Color line;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(left: 9),
    decoration: BoxDecoration(
      border: Border(left: BorderSide(color: line, width: 3)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (from != null)
          Text(
            from!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12.5),
        ),
      ],
    ),
  );
}

class _Thumbnail extends StatefulWidget {
  const _Thumbnail(this.source, this.load, this.kind);
  final String source;
  final Future<Uint8List?> Function(String) load;
  final ItemKind kind;
  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late final _image = widget.load(widget.source);
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 180,
    child: FutureBuilder(
      future: _image,
      builder: (context, s) => s.data == null
          ? ColoredBox(color: Theme.of(context).colorScheme.surfaceDim)
          : Stack(
              fit: StackFit.expand,
              children: [
                Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true),
                if (widget.kind == ItemKind.video)
                  const Icon(
                    Icons.play_circle_outline,
                    size: 48,
                    color: Colors.white,
                  ),
              ],
            ),
    ),
  );
}
