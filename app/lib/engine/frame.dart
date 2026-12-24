import 'dart:convert';
import 'dart:typed_data';

/// One protocol message: a small JSON header plus an optional binary body.
class Frame {
  Frame(this.header, [Uint8List? body]) : body = body ?? Uint8List(0);
  final Map<String, dynamic> header;
  final Uint8List body;
  String get type => header['t'] as String? ?? '';
}

const maxHeaderBytes = 256 * 1024;
const maxBodyBytes = 8 * 1024 * 1024;

/// Layout: u32 header length, u32 body length, header JSON, body.
Uint8List encodeFrame(Frame frame) {
  final header = utf8.encode(jsonEncode(frame.header));
  if (header.length > maxHeaderBytes || frame.body.length > maxBodyBytes) {
    throw const FormatException('Frame too large');
  }
  final out = Uint8List(8 + header.length + frame.body.length);
  ByteData.sublistView(out)
    ..setUint32(0, header.length)
    ..setUint32(4, frame.body.length);
  out.setAll(8, header);
  out.setAll(8 + header.length, frame.body);
  return out;
}

/// Rebuilds frames from a byte stream that may be split anywhere.
class FrameDecoder {
  final _pending = BytesBuilder(copy: false);
  int _need = 8;

  List<Frame> add(List<int> chunk) {
    _pending.add(chunk);
    if (_pending.length < _need) return const [];
    final data = _pending.takeBytes();
    final view = ByteData.sublistView(data);
    final frames = <Frame>[];
    var pos = 0;
    while (true) {
      final left = data.length - pos;
      if (left < 8) {
        _need = 8;
        break;
      }
      final headerLen = view.getUint32(pos);
      final bodyLen = view.getUint32(pos + 4);
      if (headerLen > maxHeaderBytes || bodyLen > maxBodyBytes) {
        throw const FormatException('Frame too large');
      }
      final total = 8 + headerLen + bodyLen;
      if (left < total) {
        _need = total;
        break;
      }
      final bodyStart = pos + 8 + headerLen;
      final header = jsonDecode(
        utf8.decode(Uint8List.sublistView(data, pos + 8, bodyStart)),
      );
      if (header is! Map<String, dynamic>) {
        throw const FormatException('Bad frame header');
      }
      frames.add(
        Frame(header, Uint8List.sublistView(data, bodyStart, pos + total)),
      );
      pos += total;
    }
    if (pos < data.length) _pending.add(Uint8List.sublistView(data, pos));
    return frames;
  }
}
