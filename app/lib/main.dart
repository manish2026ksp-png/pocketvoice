import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'engine.dart';
import 'wav.dart';

void main() => runApp(const PocketVoiceApp());

class PocketVoiceApp extends StatelessWidget {
  const PocketVoiceApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pocket Voice',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E)),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF0F766E), brightness: Brightness.dark),
      ),
      home: const Boot(),
    );
  }
}

/// Copies models on first run, loads the engine, then shows the app.
class Boot extends StatefulWidget {
  const Boot({super.key});
  @override
  State<Boot> createState() => _BootState();
}

class _BootState extends State<Boot> {
  final engine = PocketEngine();
  String status = 'Starting…';
  String? error;
  String? supportDir;
  String? voicesDir;
  String? audioDir;
  bool ready = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    setState(() {
      error = null;
      ready = false;
    });
    try {
      final base = await getApplicationSupportDirectory();
      supportDir = base.path;
      voicesDir = p.join(base.path, 'voices');
      await Directory(p.join(voicesDir!, '.cache')).create(recursive: true);
      audioDir = p.join(base.path, 'audio');
      await Directory(audioDir!).create(recursive: true);
      await engine.init(
        modelsDir: p.join(base.path, 'models'),
        voicesDir: voicesDir!,
        onStatus: (s) {
          if (mounted) setState(() => status = s);
        },
      );
      if (mounted) setState(() => ready = true);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  @override
  void dispose() {
    engine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ready) {
      return Home(
          engine: engine,
          supportDir: supportDir!,
          voicesDir: voicesDir!,
          audioDir: audioDir!);
    }
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: error == null
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 24),
                    Text(status, textAlign: TextAlign.center),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline,
                        size: 48, color: Theme.of(context).colorScheme.error),
                    const SizedBox(height: 16),
                    Text(error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(onPressed: _start, child: const Text('Try again')),
                  ],
                ),
        ),
      ),
    );
  }
}

class Home extends StatefulWidget {
  final PocketEngine engine;
  final String supportDir;
  final String voicesDir;
  final String audioDir;
  const Home(
      {super.key,
      required this.engine,
      required this.supportDir,
      required this.voicesDir,
      required this.audioDir});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0;
  List<File> voices = [];
  List<File> saved = [];

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final dir = Directory(widget.voicesDir);
    final list = (await dir.list().toList())
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.wav'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final audio = (await Directory(widget.audioDir).list().toList())
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.wav'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    if (mounted) {
      setState(() {
        voices = list;
        saved = audio;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      SpeakPage(
          engine: widget.engine,
          voices: voices,
          audioDir: widget.audioDir,
          onSaved: _refresh),
      VoicesPage(
        voices: voices,
        voicesDir: widget.voicesDir,
        supportDir: widget.supportDir,
        onChanged: _refresh,
      ),
      LibraryPage(engine: widget.engine, files: saved, onChanged: _refresh),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Pocket Voice')),
      body: IndexedStack(index: tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.record_voice_over), label: 'Speak'),
          NavigationDestination(icon: Icon(Icons.mic), label: 'My voices'),
          NavigationDestination(icon: Icon(Icons.library_music), label: 'Saved'),
        ],
      ),
    );
  }
}

class SpeakPage extends StatefulWidget {
  final PocketEngine engine;
  final List<File> voices;
  final String audioDir;
  final Future<void> Function() onSaved;
  const SpeakPage(
      {super.key,
      required this.engine,
      required this.voices,
      required this.audioDir,
      required this.onSaved});
  @override
  State<SpeakPage> createState() => _SpeakPageState();
}

class _SpeakPageState extends State<SpeakPage> {
  final _text = TextEditingController(
      text: 'Hello! This is my own voice, running completely on my phone.');
  String? _voice;
  bool _speaking = false;
  SpeakStats? _stats;
  String? _error;
  Uint8List? _pcm;
  String? _savedMsg;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _speak() async {
    final text = _text.text.trim();
    final voice = _selectedVoice();
    if (text.isEmpty || voice == null) return;
    setState(() {
      _speaking = true;
      _stats = null;
      _error = null;
      _pcm = null;
      _savedMsg = null;
    });
    try {
      final s = await widget.engine.speak(text, voice);
      if (mounted) {
        setState(() {
          _stats = s;
          _pcm = widget.engine.takeLastPcm();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  Future<void> _download() async {
    final pcm = _pcm;
    if (pcm == null || pcm.isEmpty) return;
    final wav = floatPcmToWav16(pcm);
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-')
        .substring(0, 19);
    final words = _text.text
        .trim()
        .split(RegExp(r'\s+'))
        .take(4)
        .join('_')
        .replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final name = '${stamp}_${words.isEmpty ? 'audio' : words}.wav';
    final path = p.join(widget.audioDir, name);
    await File(path).writeAsBytes(wav, flush: true);
    String where;
    try {
      where = await widget.engine.exportToDownloads(path, name);
    } catch (e) {
      where = 'the Saved tab';
    }
    await widget.onSaved();
    if (mounted) {
      setState(() {
        _pcm = null;
        _savedMsg = 'Saved to $where';
      });
    }
  }

  String? _selectedVoice() {
    if (widget.voices.isEmpty) return null;
    final paths = widget.voices.map((f) => f.path).toList();
    return paths.contains(_voice) ? _voice : paths.first;
  }

  @override
  Widget build(BuildContext context) {
    final voice = _selectedVoice();
    final scheme = Theme.of(context).colorScheme;
    if (voice == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'Add your voice first.\nGo to “My voices” and record a 10-second sample.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<String>(
          value: voice,
          decoration: const InputDecoration(
              labelText: 'Voice', border: OutlineInputBorder()),
          items: [
            for (final f in widget.voices)
              DropdownMenuItem(
                  value: f.path, child: Text(p.basenameWithoutExtension(f.path))),
          ],
          onChanged: _speaking ? null : (v) => setState(() => _voice = v),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _text,
          enabled: !_speaking,
          minLines: 4,
          maxLines: 8,
          decoration: const InputDecoration(
              labelText: 'Text to speak', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        _speaking
            ? FilledButton.tonalIcon(
                onPressed: widget.engine.stop,
                icon: const Icon(Icons.stop),
                label: const Text('Stop'))
            : FilledButton.icon(
                onPressed: _speak,
                icon: const Icon(Icons.play_arrow),
                label: const Text('Speak')),
        if (_pcm != null && !_speaking) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
              onPressed: _download,
              icon: const Icon(Icons.download),
              label: const Text('Download audio (WAV)')),
        ],
        if (_savedMsg != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_savedMsg!, style: TextStyle(color: scheme.primary)),
          ),
        const SizedBox(height: 16),
        if (_stats != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'First audio in ${_stats!.firstAudioMs} ms  ·  '
                '${_stats!.realtimeFactor.toStringAsFixed(1)}× real-time',
              ),
            ),
          ),
        if (_error != null)
          Text(_error!, style: TextStyle(color: scheme.error)),
        const SizedBox(height: 24),
        Text(
          'Audio is AI-generated on this device. Never use it to impersonate '
          'someone or to mislead people.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class VoicesPage extends StatelessWidget {
  final List<File> voices;
  final String voicesDir;
  final String supportDir;
  final Future<void> Function() onChanged;
  const VoicesPage(
      {super.key,
      required this.voices,
      required this.voicesDir,
      required this.supportDir,
      required this.onChanged});

  Future<bool> _ensureConsent(BuildContext context) async {
    final f = File(p.join(supportDir, 'consent_v1'));
    if (await f.exists()) return true;
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
        context: context, builder: (_) => const ConsentDialog());
    if (ok == true) {
      await f.writeAsString(DateTime.now().toIso8601String());
      return true;
    }
    return false;
  }

  Future<void> _add(BuildContext context) async {
    if (!await _ensureConsent(context)) return;
    if (!context.mounted) return;
    final saved = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => RecordDialog(voicesDir: voicesDir));
    if (saved != null) await onChanged();
  }

  Future<void> _delete(File f) async {
    final cache = Directory(p.join(voicesDir, '.cache'));
    final stem = p.basename(f.path);
    if (await cache.exists()) {
      await for (final e in cache.list()) {
        if (p.basename(e.path).startsWith(stem)) await e.delete();
      }
    }
    await f.delete();
    await onChanged();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: voices.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                    'No voices yet.\nTap “Add my voice” and read a short sentence.',
                    textAlign: TextAlign.center),
              ),
            )
          : ListView(
              children: [
                for (final f in voices)
                  ListTile(
                    leading: const Icon(Icons.graphic_eq),
                    title: Text(p.basenameWithoutExtension(f.path)),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _delete(f),
                    ),
                  ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context),
        icon: const Icon(Icons.add),
        label: const Text('Add my voice'),
      ),
    );
  }
}

class ConsentDialog extends StatefulWidget {
  const ConsentDialog({super.key});
  @override
  State<ConsentDialog> createState() => _ConsentDialogState();
}

class _ConsentDialogState extends State<ConsentDialog> {
  bool agreed = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Before you clone a voice'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
              'Voice samples stay on this phone. Nothing is uploaded.\n\n'
              'Only clone a voice if it is your own, or if the speaker has '
              'clearly given you permission.'),
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: agreed,
            onChanged: (v) => setState(() => agreed = v ?? false),
            title: const Text('This is my voice, or I have explicit permission.'),
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: agreed ? () => Navigator.pop(context, true) : null,
            child: const Text('Continue')),
      ],
    );
  }
}

class RecordDialog extends StatefulWidget {
  final String voicesDir;
  const RecordDialog({super.key, required this.voicesDir});
  @override
  State<RecordDialog> createState() => _RecordDialogState();
}

class _RecordDialogState extends State<RecordDialog> {
  static const _secs = 10;
  final _name = TextEditingController(text: 'My voice');
  final _rec = AudioRecorder();
  Timer? _timer;
  int _left = 0;
  bool _recording = false;
  String? _err;

  @override
  void dispose() {
    _timer?.cancel();
    _rec.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final clean =
        _name.text.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim().replaceAll(' ', '_');
    if (clean.isEmpty) {
      setState(() => _err = 'Give this voice a name.');
      return;
    }
    if (!await _rec.hasPermission()) {
      setState(() => _err = 'Microphone permission is needed.');
      return;
    }
    final path = p.join(widget.voicesDir, '$clean.wav');
    await _rec.start(
      const RecordConfig(
          encoder: AudioEncoder.wav, sampleRate: 24000, numChannels: 1),
      path: path,
    );
    setState(() {
      _recording = true;
      _left = _secs;
      _err = null;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (t) async {
      setState(() => _left--);
      if (_left <= 0) {
        t.cancel();
        final out = await _rec.stop();
        if (mounted) Navigator.pop(context, out);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Record your voice'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            enabled: !_recording,
            decoration: const InputDecoration(labelText: 'Voice name'),
          ),
          const SizedBox(height: 16),
          const Text('Find a quiet spot. When you start, read this aloud:'),
          const SizedBox(height: 8),
          const Text(
            '“Hello! This is my voice. I am recording a short sample so that '
            'this app can speak in my voice, clearly and naturally.”',
            style: TextStyle(fontStyle: FontStyle.italic),
          ),
          if (_recording) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: 1 - _left / _secs),
            const SizedBox(height: 8),
            Text('Recording… $_left s'),
          ],
          if (_err != null) ...[
            const SizedBox(height: 8),
            Text(_err!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ],
      ),
      actions: [
        if (!_recording)
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (!_recording)
          FilledButton(onPressed: _start, child: const Text('Start (10 s)')),
      ],
    );
  }
}


class LibraryPage extends StatefulWidget {
  final PocketEngine engine;
  final List<File> files;
  final Future<void> Function() onChanged;
  const LibraryPage(
      {super.key,
      required this.engine,
      required this.files,
      required this.onChanged});
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  String? _playing;

  Future<void> _toggle(File f) async {
    if (_playing == f.path) {
      widget.engine.stopPlayback();
      return;
    }
    if (_playing != null) return;
    setState(() => _playing = f.path);
    try {
      await widget.engine.playWav(f.path);
    } finally {
      if (mounted) setState(() => _playing = null);
    }
  }

  Future<void> _export(File f) async {
    String msg;
    try {
      final where =
          await widget.engine.exportToDownloads(f.path, p.basename(f.path));
      msg = 'Saved to $where';
    } catch (e) {
      msg = 'Could not export: $e';
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  Future<void> _delete(File f) async {
    if (_playing == f.path) widget.engine.stopPlayback();
    await f.delete();
    await widget.onChanged();
  }

  String _info(File f) {
    final bytes = f.lengthSync();
    final secs = ((bytes - 44) / 2 / 24000).round();
    return '$secs s  ·  ${(bytes / 1024).round()} KB';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.files.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
              'Nothing saved yet.\nGenerate speech, then tap “Download audio”.',
              textAlign: TextAlign.center),
        ),
      );
    }
    return ListView(
      children: [
        for (final f in widget.files)
          ListTile(
            title: Text(p.basenameWithoutExtension(f.path),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(_info(f)),
            leading: IconButton(
              icon: Icon(_playing == f.path ? Icons.stop : Icons.play_arrow),
              onPressed: () => _toggle(f),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                    icon: const Icon(Icons.download),
                    onPressed: () => _export(f)),
                IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _delete(f)),
              ],
            ),
          ),
      ],
    );
  }
}
