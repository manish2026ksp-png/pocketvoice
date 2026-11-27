import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

// ---- C API of libpocket_tts.so (from PocketTTS.cpp) ----
typedef _CreateC = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>,
    Pointer<Utf8>, Pointer<Utf8>, Float, Int32, Int32);
typedef _CreateD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>,
    Pointer<Utf8>, Pointer<Utf8>, double, int, int);
typedef _WarmupC = Double Function(Pointer<Void>);
typedef _WarmupD = double Function(Pointer<Void>);
typedef _StreamStartC = Pointer<Void> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _StreamReadC = Int32 Function(
    Pointer<Void>, Pointer<Pointer<Float>>, Pointer<Int32>);
typedef _StreamReadD = int Function(
    Pointer<Void>, Pointer<Pointer<Float>>, Pointer<Int32>);
typedef _VoidPtrC = Void Function(Pointer<Void>);
typedef _VoidPtrD = void Function(Pointer<Void>);
typedef _FreeAudioC = Void Function(Pointer<Float>);
typedef _FreeAudioD = void Function(Pointer<Float>);

/// Runs in a background isolate: owns the native engine and streams PCM chunks back.
void _workerMain(SendPort mainPort) {
  final rx = ReceivePort();
  mainPort.send(rx.sendPort);

  Pointer<Void> handle = nullptr;
  bool cancel = false;
  bool busy = false;

  late final DynamicLibrary lib;
  late final _CreateD create;
  late final _WarmupD warmup;
  late final Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
      streamStart;
  late final _StreamReadD streamRead;
  late final _VoidPtrD streamEnd;
  late final _FreeAudioD freeAudio;
  late final _VoidPtrD destroy;

  rx.listen((dynamic raw) async {
    final m = raw as Map;
    switch (m['cmd']) {
      case 'init':
        try {
          lib = DynamicLibrary.open('libpocket_tts.so');
          create = lib.lookupFunction<_CreateC, _CreateD>('ptt_create');
          warmup = lib.lookupFunction<_WarmupC, _WarmupD>('ptt_warmup');
          streamStart = lib.lookupFunction<_StreamStartC,
              Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>(
              'ptt_stream_start');
          streamRead =
              lib.lookupFunction<_StreamReadC, _StreamReadD>('ptt_stream_read');
          streamEnd = lib.lookupFunction<_VoidPtrC, _VoidPtrD>('ptt_stream_end');
          freeAudio =
              lib.lookupFunction<_FreeAudioC, _FreeAudioD>('ptt_free_audio');
          destroy = lib.lookupFunction<_VoidPtrC, _VoidPtrD>('ptt_destroy');

          final models = (m['models'] as String);
          final a = models.toNativeUtf8();
          final b = (m['voices'] as String).toNativeUtf8();
          final c = '$models/tokenizer.model'.toNativeUtf8();
          final d = 'int8'.toNativeUtf8();
          handle = create(a, b, c, d, 0.7, 1, 0);
          malloc.free(a);
          malloc.free(b);
          malloc.free(c);
          malloc.free(d);
          if (handle == nullptr) {
            mainPort.send({'type': 'error', 'msg': 'Engine could not load the models.'});
            return;
          }
          final ms = warmup(handle);
          mainPort.send({'type': 'ready', 'warmup': ms});
        } catch (e) {
          mainPort.send({'type': 'error', 'msg': 'Engine init failed: $e'});
        }
        break;

      case 'cancel':
        cancel = true;
        break;

      case 'speak':
        if (busy || handle == nullptr) return;
        busy = true;
        cancel = false;
        final t = (m['text'] as String).toNativeUtf8();
        final v = (m['voice'] as String).toNativeUtf8();
        final ctx = streamStart(handle, t, v);
        malloc.free(t);
        malloc.free(v);
        if (ctx == nullptr) {
          busy = false;
          mainPort.send({'type': 'error', 'msg': 'Could not start synthesis.'});
          return;
        }
        final outP = malloc<Pointer<Float>>();
        final outL = malloc<Int32>();
        try {
          while (!cancel) {
            final r = streamRead(ctx, outP, outL);
            if (r <= 0) break;
            final p = outP.value;
            final copy = Float32List.fromList(p.asTypedList(outL.value));
            freeAudio(p);
            mainPort.send({
              'type': 'chunk',
              'data': TransferableTypedData.fromList([copy]),
            });
            // yield so a 'cancel' message can be processed
            await Future<void>.delayed(Duration.zero);
          }
        } finally {
          streamEnd(ctx);
          malloc.free(outP);
          malloc.free(outL);
          busy = false;
          mainPort.send({'type': cancel ? 'cancelled' : 'done'});
        }
        break;

      case 'dispose':
        if (handle != nullptr) destroy(handle);
        handle = nullptr;
        rx.close();
        break;
    }
  });
}

class SpeakStats {
  final int firstAudioMs;
  final int totalMs;
  final double audioSeconds;
  const SpeakStats(this.firstAudioMs, this.totalMs, this.audioSeconds);

  /// >1.0 means faster than real time.
  double get realtimeFactor =>
      totalMs == 0 ? 0 : audioSeconds / (totalMs / 1000.0);
}

class PocketEngine {
  static const _ch = MethodChannel('pocketvoice/native');
  static const _sampleRate = 24000;

  Isolate? _isolate;
  SendPort? _send;
  StreamSubscription? _sub;
  Completer<void>? _ready;
  Completer<SpeakStats>? _speaking;
  Future<void> _writeChain = Future.value();
  Stopwatch? _sw;
  final BytesBuilder _pcm = BytesBuilder(copy: false);
  Uint8List? _lastPcm;
  bool _playing = false;
  int _firstMs = -1;
  int _samples = 0;

  /// Copies the bundled models out of the APK (first run only), then loads the engine.
  Future<void> init({
    required String modelsDir,
    required String voicesDir,
    void Function(String status)? onStatus,
  }) async {
    onStatus?.call('Setting up (first time only)…');
    await _ch.invokeMethod('copyModels', {'dest': modelsDir});

    onStatus?.call('Loading voice engine…');
    final rp = ReceivePort();
    _isolate = await Isolate.spawn(_workerMain, rp.sendPort);
    _ready = Completer<void>();
    final firstMsg = Completer<SendPort>();
    _sub = rp.listen((dynamic msg) {
      if (msg is SendPort) {
        firstMsg.complete(msg);
        return;
      }
      _onWorker(msg as Map);
    });
    _send = await firstMsg.future;
    _send!.send({'cmd': 'init', 'models': modelsDir, 'voices': voicesDir});
    await _ready!.future;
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
        }
        break;
      case 'chunk':
        final bytes = (m['data'] as TransferableTypedData).materialize().asUint8List();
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
          await _ch.invokeMethod('audioStop', {'drain': !cancelled});
          if (_speaking != null && !_speaking!.isCompleted) {
            _speaking!.complete(stats);
          }
        });
        break;
    }
  }

  /// Streams speech to the speaker. Completes when playback has finished.
  /// [voicePath] is an absolute path to the reference recording (wav/mp3/flac).
  Future<SpeakStats> speak(String text, String voicePath) async {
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
    _send!.send({'cmd': 'speak', 'text': text, 'voice': voicePath});
    return _speaking!.future;
  }

  /// Raw float32 PCM (24 kHz mono) of the last finished synthesis, once.
  Uint8List? takeLastPcm() {
    final b = _lastPcm;
    _lastPcm = null;
    return b;
  }

  /// Copies a saved file to the phone's public Downloads/PocketVoice folder.
  Future<String> exportToDownloads(String path, String name) async {
    final r = await _ch.invokeMethod<String>(
        'saveToDownloads', {'path': path, 'name': name});
    return r ?? 'Downloads';
  }

  /// Plays a WAV written by this app (16-bit mono 24 kHz, 44-byte header).
  Future<void> playWav(String path) async {
    final bytes = await File(path).readAsBytes();
    final data = ByteData.sublistView(bytes);
    const header = 44;
    final n = (bytes.length - header) ~/ 2;
    _playing = true;
    await _ch.invokeMethod('audioStart');
    const chunk = 4800; // 200 ms
    for (var i = 0; i < n && _playing; i += chunk) {
      final m = (i + chunk > n) ? n - i : chunk;
      final f = Float32List(m);
      for (var j = 0; j < m; j++) {
        f[j] = data.getInt16(header + (i + j) * 2, Endian.little) / 32768.0;
      }
      await _ch.invokeMethod('audioWrite', {'data': f.buffer.asUint8List()});
    }
    final cancelled = !_playing;
    _playing = false;
    await _ch.invokeMethod('audioStop', {'drain': !cancelled});
  }

  void stopPlayback() => _playing = false;

  void stop() => _send?.send({'cmd': 'cancel'});

  void dispose() {
    _send?.send({'cmd': 'dispose'});
    _sub?.cancel();
    _isolate?.kill(priority: Isolate.beforeNextEvent);
  }
}
