#!/usr/bin/env bash
# Generates the Android scaffolding with `flutter create`, then applies our files on top.
# Usage: scripts/apply_android_overlay.sh <repo-root>
set -euo pipefail
ROOT="$1"
TMP="$(mktemp -d)"
flutter create --org com.melyqon --project-name pocketvoice --platforms=android --empty "$TMP/gen"
rm -rf "$ROOT/app/android"
cp -r "$TMP/gen/android" "$ROOT/app/android"

# Kotlin bridge (model copy + streaming audio)
KDIR="$ROOT/app/android/app/src/main/kotlin/com/melyqon/pocketvoice"
mkdir -p "$KDIR"
cp "$ROOT/app/overlay/kotlin/MainActivity.kt" "$KDIR/MainActivity.kt"

# Microphone permission
MANIFEST="$ROOT/app/android/app/src/main/AndroidManifest.xml"
python3 - "$MANIFEST" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
for perm in ('<uses-permission android:name="android.permission.RECORD_AUDIO"/>',
             '<uses-permission android:name="android.permission.INTERNET"/>'):
    if perm not in s:
        s = s.replace("<application", perm + "\n    <application", 1)
open(p, "w", encoding="utf-8").write(s)
PY
grep -q RECORD_AUDIO "$MANIFEST" && grep -q "permission.INTERNET" "$MANIFEST"
echo "Overlay applied."
