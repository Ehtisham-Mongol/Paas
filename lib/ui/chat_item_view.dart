import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/history.dart';
import 'theme.dart';

class ItemActions {
  const ItemActions({
    required this.open,
    required this.togglePause,
    required this.cancel,
    required this.retry,
    required this.thumbnail,
  });
  final void Function(ChatItem) open, togglePause, cancel, retry;
  final Future<Uint8List?> Function(String source) thumbnail;
}

class ChatItemView extends StatelessWidget {
  const ChatItemView(this.item, this.actions, {this.playing = false, super.key});
  final ChatItem item;
  final ItemActions actions;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width * .8;
    return Align(
      alignment: item.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3, horizontal: 12),
        constraints: BoxConstraints(maxWidth: width > 460 ? 460 : width),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: item.mine
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14).copyWith(
            bottomRight: item.mine ? const Radius.circular(3) : null,
            bottomLeft: item.mine ? null : const Radius.circular(3),
          ),
        ),
        child: item.isFile ? _file(context) : _text(context),
      ),
    );
  }

  Widget _text(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        SelectableText(item.text),
        _stamp(context),
      ],
    ),
  );

  Widget _stamp(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(clockText(item.time), style: Theme.of(context).textTheme.labelSmall),
      if (item.mine) ...[
        const SizedBox(width: 4),
        Icon(
          item.state == ItemState.done ? Icons.done_all : Icons.schedule,
          size: 14,
          semanticLabel: item.state == ItemState.done
              ? 'Delivered'
              : 'Waiting',
        ),
      ],
    ],
  );

  String get _status {
    final progress = '${sizeText(item.bytes)} / ${sizeText(item.size)}';
    return switch (item.state) {
      ItemState.waiting => item.bytes > 0 ? '$progress, waiting' : '${sizeText(item.size)}, waiting',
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

  Widget _file(BuildContext context) {
    final fraction = item.size == 0 ? 0.0 : item.bytes / item.size;
    final done = item.state == ItemState.done;
    final canOpen = item.source != null && (done || item.mine);
    final picture =
        (item.kind == ItemKind.image || item.kind == ItemKind.video) && canOpen;
    return InkWell(
      onTap: canOpen ? () => actions.open(item) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (picture)
            _Thumbnail(item.source!, actions.thumbnail, item.kind),
          Stack(
            children: [
              // The card itself fills up, so progress reads from a distance.
              if (item.isOpen)
                Positioned.fill(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: fraction.clamp(0.0, 1.0)),
                    duration: const Duration(milliseconds: 350),
                    curve: Curves.easeOut,
                    builder: (context, v, _) => FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: v,
                      child: ColoredBox(color: progressFill(context)),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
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
                          Text(
                            _status,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: item.state == ItemState.failed
                                      ? Theme.of(context).colorScheme.error
                                      : null,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                          ),
                        ],
                      ),
                    ),
                    if (item.isOpen) ...[
                      IconButton(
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
                        tooltip: 'Cancel',
                        icon: const Icon(Icons.close),
                        onPressed: () => actions.cancel(item),
                      ),
                    ] else if (item.mine && !done)
                      IconButton(
                        tooltip: 'Send again',
                        icon: const Icon(Icons.refresh),
                        onPressed: () => actions.retry(item),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _stamp(context),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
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
