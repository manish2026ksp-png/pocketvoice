import 'dart:typed_data';

/// Converts raw float32 PCM (mono) bytes to a 16-bit PCM WAV file.
Uint8List floatPcmToWav16(Uint8List floatBytes, {int sampleRate = 24000}) {
  final n = floatBytes.lengthInBytes ~/ 4;
  final src = ByteData.sublistView(floatBytes);
  final out = ByteData(44 + n * 2);

  void tag(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      out.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  out.setUint32(4, 36 + n * 2, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little); // PCM
  out.setUint16(22, 1, Endian.little); // mono
  out.setUint32(24, sampleRate, Endian.little);
  out.setUint32(28, sampleRate * 2, Endian.little);
  out.setUint16(32, 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  out.setUint32(40, n * 2, Endian.little);

  for (var i = 0; i < n; i++) {
    var v = src.getFloat32(i * 4, Endian.host);
    if (v.isNaN) v = 0;
    if (v > 1) v = 1;
    if (v < -1) v = -1;
    out.setInt16(44 + i * 2, (v * 32767).round(), Endian.little);
  }
  return out.buffer.asUint8List();
}
