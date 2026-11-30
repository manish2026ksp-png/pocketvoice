import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import 'engine.dart' show SpeakStats;

/// One selectable voice. [sid] is the speaker id inside Kokoro's voices.bin.
class LangVoice {
  final String label;
  final int sid;
  const LangVoice(this.label, this.sid);
}

/// A language offered in "Languages" mode. [code] is the espeak voice for
/// languages that are not handled by the English/Chinese lexicons.
class LangOption {
  final String name;
  final String code;
  final List<LangVoice> voices;
  const LangOption(this.name, this.code, this.voices);
}

// Speaker ids come from sherpa-onnx scripts/kokoro/v1.0/generate_voices_bin.py
const kLanguages = <LangOption>[
  LangOption('Hindi (हिन्दी)', 'hi', [
    LangVoice('Female · Alpha', 31),
    LangVoice('Female · Beta', 32),
    LangVoice('Male · Omega', 33),
    LangVoice('Male · Psi', 34),
  ]),
  LangOption('English (US)', '', [
    LangVoice('Female · Heart', 3),
    LangVoice('Female · Bella', 2),
    LangVoice('Male · Michael', 16),
    LangVoice('Male · Adam', 11),
  ]),
  LangOption('English (UK)', '', [
    LangVoice('Female · Emma', 21),
    LangVoice('Female · Alice', 20),
    LangVoice('Male · George', 26),
    LangVoice('Male · Daniel', 24),
  ]),
  LangOption('Spanish', 'es', [
    LangVoice('Female · Dora', 28),
    LangVoice('Male · Alex', 29),
  ]),
  LangOption('French', 'fr', [LangVoice('Female · Siwis', 30)]),
  LangOption('Italian', 'it', [
    LangVoice('Female · Sara', 35),
    LangVoice('Male · Nicola', 36),
  ]),
  LangOption('Portuguese (Brazil)', 'pt-br', [
    LangVoice('Female · Dora', 42),
    LangVoice('Male · Alex', 43),
    LangVoice('Male · Santa', 44),
  ]),
  LangOption('Chinese', '', [
    LangVoice('Female · Xiaobei', 45),
    LangVoice('Female · Xiaoni', 46),
    LangVoice('Male · Yunjian', 49),
    LangVoice('Male · Yunxi', 50),
  ]),
];

/// Splits text into short pieces so the first audio starts quickly.
List<String> splitSentences(String text, {int maxLen = 200}) {
  final raw = text.trim().split(RegExp(r'(?<=[.!?।॥\n])\s+'));
  final out = <String>[];
  for (var s in raw) {
    s = s.trim();
    while (s.length > maxLen) {
      var cut = s.lastIndexOf(RegExp(r'[,;:،、]'), maxLen);
      if (cut < maxLen ~/ 2) cut = s.lastIndexOf(' ', maxLen);
      if (cut <= 0) cut = maxLen - 1;
      out.add(s.substring(0, cut + 1).trim());
      s = s.substring(cut + 1).trim();
    }
    if (s.isNotEmpty) out.add(s);
  }
  return out;
}

so.OfflineTts _createTts(String dir, String lang) {
  String f(String n) => p.join(dir, n);
  bool has(String n) => File(f(n)).existsSync() || Directory(f(n)).existsSync();

  final modelFile = has('model.int8.onnx') ? 'model.int8.onnx' : 'model.onnx';
  // English / Chinese are handled by lexicons; other languages by the espeak voice [lang].
  final useLexicon = lang.isEmpty;
  final lexicon = !useLexicon
      ? ''
      : ['lexicon-us-en.txt', 'lexicon-zh.txt']
          .where(has)
          .map(f)
          .join(',');
  final fsts = ['date-zh.fst', 'phone-zh.fst', 'number-zh.fst']
      .where(has)
      .map(f)
      .join(',');

  final kokoro = so.OfflineTtsKokoroModelConfig(
    model: f(modelFile),
    voices: f('voices.bin'),
    tokens: f('tokens.txt'),
    dataDir: f('espeak-ng-data'),
    lexicon: lexicon,
    lang: lang,
  );
  final model = so.OfflineTtsModelConfig(
    kokoro: kokoro,
    numThreads: max(2, min(4, Platform.numberOfProcessors)),
    debug: false,
    provider: 'cpu',
  );
  return so.OfflineTts(so.OfflineTtsConfig(model: model, ruleFsts: fsts));
}

void _langWorker(SendPort mainPort) {
  final rx = ReceivePort();
  mainPort.send(rx.sendPort);

  so.OfflineTts? tts;
  var bindingsReady = false;
  var cancel = false;
  var busy = false;

  rx.listen((dynamic raw) async {
    final m = raw as Map;
    switch (m['cmd']) {
      case 'load':
        try {
          if (!bindingsReady) {
            so.initBindings();
            bindingsReady = true;
          }
          tts?.free();
          tts = null;
          tts = _createTts(m['dir'] as String, m['lang'] as String);
          mainPort.send({'type': 'ready'});
        } catch (e) {
          mainPort.send({'type': 'error', 'msg': 'Language engine failed to load: $e'});
        }
        break;

      case 'unload':
        tts?.free();
        tts = null;
        break;

      case 'cancel':
        cancel = true;
        break;

      case 'speak':
        if (busy || tts == null) return;
        busy = true;
        cancel = false;
        try {
          for (final s in splitSentences(m['text'] as String)) {
            if (cancel) break;
            final a = tts!.generate(
              text: s,
              sid: m['sid'] as int,
              speed: (m['speed'] as num).toDouble(),
            );
            if (a.samples.isEmpty) continue;
            mainPort.send({
              'type': 'chunk',
              'data': TransferableTypedData.fromList([a.samples]),
            });
            await Future<void>.delayed(Duration.zero); // lets 'cancel' arrive
          }
        } catch (e) {
          mainPort.send({'type': 'error', 'msg': 'Speech failed: $e'});
        } finally {
          busy = false;
          mainPort.send({'type': cancel ? 'cancelled' : 'done'});
        }
        break;

      case 'dispose':
        tts?.free();
        tts = null;
        rx.close();
        break;
    }
  });
}

/// Multilingual voices (Kokoro via sherpa-onnx). Lives in a worker isolate.
class LangEngine {
  static const _ch = MethodChannel('pocketvoice/native');
  static const _sampleRate = 24000;

  Isolate? _isolate;
  SendPort? _send;
  StreamSubscription? _sub;
  Completer<void>? _ready;
  Completer<SpeakStats>? _speaking;
  Future<void> _writeChain = Future.value();
  Stopwatch? _sw;
  int _firstMs = -1;
  int _samples = 0;
  final BytesBuilder _pcm = BytesBuilder(copy: false);
  Uint8List? _lastPcm;
  String? _loadedKey;

  bool get isLoaded => _loadedKey != null;

  Future<void> _ensureWorker() async {
    if (_send != null) return;
    final rp = ReceivePort();
    _isolate = await Isolate.spawn(_langWorker, rp.sendPort);
    final first = Completer<SendPort>();
    _sub = rp.listen((dynamic msg) {
      if (msg is SendPort) {
        first.complete(msg);
        return;
      }
      _onWorker(msg as Map);
    });
    _send = await first.future;
  }

  /// Loads the model for [lang] (a no-op if it is already loaded).
  Future<void> ensureLoaded(String dir, String lang) async {
    final key = '$dir|$lang';
    if (_loadedKey == key) return;
    await _ensureWorker();
    _loadedKey = null;
    _ready = Completer<void>();
    _send!.send({'cmd': 'load', 'dir': dir, 'lang': lang});
    await _ready!.future;
    _loadedKey = key;
  }

  /// Frees the model's memory (e.g. when the user goes back to cloned voices).
  void unload() {
    _send?.send({'cmd': 'unload'});
    _loadedKey = null;
  }

  void _onWorker(Map m) {
    switch (m['type']) {
      case 'ready':
        _ready?.complete();
        break;
      case 'error':
        final err = StateError(m['msg'] as String);
        if (_ready != null && !_ready!.isCompleted) {
          _ready!.completeError(err);
        } else if (_speaking != null && !_speaking!.isCompleted) {
          _speaking!.completeError(err);
          _ch.invokeMethod('audioStop', {'drain': false});
        }
        break;
      case 'chunk':
        final bytes =
            (m['data'] as TransferableTypedData).materialize().asUint8List();
        _firstMs = _firstMs < 0 ? _sw!.elapsedMilliseconds : _firstMs;
        _samples += bytes.length ~/ 4;
        _pcm.add(bytes);
        _writeChain = _writeChain
            .then((_) => _ch.invokeMethod('audioWrite', {'data': bytes}))
            .catchError((_) {});
        break;
      case 'done':
      case 'cancelled':
        final cancelled = m['type'] == 'cancelled';
        _lastPcm = Uint8List.fromList(_pcm.takeBytes());
        final stats = SpeakStats(_firstMs < 0 ? 0 : _firstMs,
            _sw?.elapsedMilliseconds ?? 0, _samples / _sampleRate);
        _writeChain.then((_) async {
          if (_speaking != null && !_speaking!.isCompleted) {
            await _ch.invokeMethod('audioStop', {'drain': !cancelled});
            _speaking!.complete(stats);
          }
        });
        break;
    }
  }

  Future<SpeakStats> speak(String text, int sid, {double speed = 1.0}) async {
    if (_speaking != null && !_speaking!.isCompleted) {
      throw StateError('Already speaking.');
    }
    _speaking = Completer<SpeakStats>();
    _firstMs = -1;
    _samples = 0;
    _writeChain = Future.value();
    _pcm.clear();
    _lastPcm = null;
    _sw = Stopwatch()..start();
    await _ch.invokeMethod('audioStart');
    _send!.send({'cmd': 'speak', 'text': text, 'sid': sid, 'speed': speed});
    return _speaking!.future;
  }

  Uint8List? takeLastPcm() {
    final b = _lastPcm;
    _lastPcm = null;
    return b;
  }

  void stop() => _send?.send({'cmd': 'cancel'});

  void dispose() {
    _send?.send({'cmd': 'dispose'});
    _sub?.cancel();
    _isolate?.kill(priority: Isolate.beforeNextEvent);
  }
}
