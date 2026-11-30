import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Where language packs are downloaded from. Set at build time:
/// --dart-define=PACK_BASE_URL=https://github.com/<owner>/<repo>/releases/download/lang-packs
const String kPackBaseUrl = String.fromEnvironment('PACK_BASE_URL');
const String kPackFile = 'lang-kokoro-v1.zip';

/// Downloads, verifies, installs and removes the multilingual voice pack.
class PackManager {
  PackManager(this.packsDir);

  final String packsDir;
  static const _ch = MethodChannel('pocketvoice/native');

  String get kokoroDir => p.join(packsDir, 'kokoro');
  bool get installed => File(p.join(kokoroDir, '.complete')).existsSync();

  Future<void> download(
      void Function(double fraction, String status) onProgress) async {
    if (kPackBaseUrl.isEmpty) {
      throw StateError('This build has no language pack address (PACK_BASE_URL).');
    }
    await Directory(packsDir).create(recursive: true);
    final part = File(p.join(packsDir, '$kPackFile.part'));
    if (await part.exists()) await part.delete();

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      onProgress(0, 'Connecting…');
      final shaRes = await (await client
              .getUrl(Uri.parse('$kPackBaseUrl/$kPackFile.sha256')))
          .close();
      if (shaRes.statusCode != 200) {
        await shaRes.drain<void>();
        throw HttpException(
            'Pack not found (HTTP ${shaRes.statusCode}). The GitHub release must be public.');
      }
      final expected = (await shaRes.transform(utf8.decoder).join())
          .trim()
          .split(RegExp(r'\s+'))
          .first
          .toLowerCase();

      final res =
          await (await client.getUrl(Uri.parse('$kPackBaseUrl/$kPackFile'))).close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('Download failed (HTTP ${res.statusCode}).');
      }
      final total = res.contentLength;
      var got = 0;
      final sink = part.openWrite();
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        onProgress(total > 0 ? got / total : 0,
            'Downloading… ${(got / 1048576).round()} MB');
      }
      await sink.flush();
      await sink.close();

      onProgress(1, 'Checking the download…');
      final actual =
          await _ch.invokeMethod<String>('sha256', {'path': part.path});
      if (actual == null || actual.toLowerCase() != expected) {
        throw StateError('The download is damaged. Please try again.');
      }

      onProgress(1, 'Installing…');
      final dest = Directory(kokoroDir);
      if (await dest.exists()) await dest.delete(recursive: true);
      await _ch.invokeMethod('unzip', {'src': part.path, 'dest': kokoroDir});
      await File(p.join(kokoroDir, '.complete')).writeAsString('1');
    } finally {
      client.close(force: true);
      if (await part.exists()) await part.delete();
    }
  }

  Future<void> delete() async {
    final d = Directory(kokoroDir);
    if (await d.exists()) await d.delete(recursive: true);
  }
}
