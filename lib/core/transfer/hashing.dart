import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

/// Streams [file] through SHA-256 without loading it in memory.
Future<String> sha256OfFile(File file, {void Function(int bytes)? onProgress}) =>
    sha256OfStream(file.openRead(), onProgress: onProgress);

Future<String> sha256OfStream(Stream<List<int>> source, {void Function(int bytes)? onProgress}) async {
  late crypto.Digest result;
  final sink = crypto.sha256.startChunkedConversion(
      _Capture((d) => result = d));
  var done = 0;
  await for (final chunk in source) {
    sink.add(chunk);
    done += chunk.length;
    onProgress?.call(done);
  }
  sink.close();
  return result.toString();
}

class _Capture implements Sink<crypto.Digest> {
  _Capture(this.onDigest);
  final void Function(crypto.Digest) onDigest;
  @override
  void add(crypto.Digest data) => onDigest(data);
  @override
  void close() {}
}
