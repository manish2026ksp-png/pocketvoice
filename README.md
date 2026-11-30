# Pocket Voice

Offline voice-cloning text-to-speech for Android. Everything runs on the phone: no server, no upload.

- **Engine:** [PocketTTS.cpp](https://github.com/VolgaGerm/PocketTTS.cpp) (MIT) running Kyutai's Pocket TTS (CC BY 4.0) through ONNX Runtime, int8.
- **App:** Flutter UI + Dart FFI. A small Kotlin layer copies the bundled models out of the APK on first launch and plays audio with `AudioTrack` as it is generated.
- **One install:** the models are inside the APK. No separate download.

## Release (no local setup needed)

1. Create a GitHub repo and push this folder.
2. (Recommended, once) add a signing key so new builds install over old ones:
   ```bash
   keytool -genkey -v -keystore debug.keystore -storepass android -alias androiddebugkey \
     -keypass android -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Android Debug,O=Android,C=US"
   base64 -w0 debug.keystore      # paste into repo secret ANDROID_DEBUG_KEYSTORE_B64
   ```
3. Tag a release: `git tag v0.1.0 && git push origin v0.1.0`
   (or run the workflow manually from the Actions tab; the APK is then an artifact).
4. The workflow `build-and-release` does, in order:
   - **models**: exports the ONNX models from the ungated weights.
   - **smoke**: builds the engine on Linux, clones a test voice, synthesizes, and checks the audio is real. If this fails, nothing ships.
   - **android**: builds the native library with the NDK, builds the app, attaches `app-release.apk` to the GitHub Release.

## Languages mode

- Optional download (about 130 MB, once) of Kokoro-82M voices: Hindi, English (US/UK), Spanish, French, Italian, Portuguese (Brazil), Chinese. After that it works offline.
- The workflow publishes the pack to a release called `lang-packs`. **The repo (or at least that release) must be public**, otherwise the app gets HTTP 404 when downloading.
- Voice cloning stays English-only (Pocket TTS). Language voices are fixed voices, not clones.
- The cloning engine ships its own renamed ONNX Runtime (`libort_pocket.so`) so it never clashes with the one inside `sherpa_onnx`.
- The app uses `sherpa_onnx` 1.12.40 on purpose: 2.x removed the phonemizer that Hindi needs.
- eSpeak NG (GPL-3.0) is part of that phonemizer. Before selling the app commercially, get a licence review.

## Known limits (read these)

- **Cloned voices are English only** (Pocket TTS). Other languages use Languages mode.
- **APK is large** (roughly 230 MB): the models alone are about 200 MB. Installed, it also holds a copy of the models in app storage, so plan for about 450 MB of free space.
- **Not yet run on a real phone.** The pipeline is checked by CI on Linux, but the Android build and on-device speed have not been measured. The first CI run may need fixes; send the failing log.
- **Voice cloning consent:** the app asks for confirmation before recording. Keep that, and keep the "AI-generated" notice.

## Licences

- PocketTTS.cpp: MIT
- Pocket TTS weights (Kyutai) and the ONNX exports: CC BY 4.0. **You must credit Kyutai** (add it to your app's About/store page).
- ONNX Runtime: MIT
