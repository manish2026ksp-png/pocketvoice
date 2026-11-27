#!/usr/bin/env bash
# Fetches the pinned PocketTTS.cpp (MIT) source into engine/PocketTTS.cpp
set -euo pipefail
: "${PTT_SHA:?PTT_SHA must be set}"
DEST="engine/PocketTTS.cpp"
if [ -f "$DEST/pocket_tts.cpp" ]; then echo "engine already present"; exit 0; fi
mkdir -p "$DEST"
git -C "$DEST" init -q
git -C "$DEST" remote add origin https://github.com/VolgaGerm/PocketTTS.cpp.git
git -C "$DEST" fetch -q --depth 1 origin "$PTT_SHA"
git -C "$DEST" checkout -q FETCH_HEAD
echo "engine at $(git -C "$DEST" rev-parse HEAD)"
