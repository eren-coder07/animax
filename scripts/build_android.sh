#!/usr/bin/env bash
# Builds «مشغّل أنيماكس» first, bundles it inside Animax, then builds Animax.
# Usage: scripts/build_android.sh <tag> [extra flutter build args…]
#   scripts/build_android.sh universal
#   scripts/build_android.sh 32bit --target-platform android-arm --split-per-abi
# Output: dist/animax-<tag>.apk (with the player inside) and
#         dist/animax-player-<tag>.apk (the player on its own).
set -euo pipefail
cd "$(dirname "$0")/.."
TAG=${1:?tag}; shift
FLUTTER=${FLUTTER:-flutter}
OUT=build/app/outputs/flutter-apk
COMMON=(--release --dart-define=cronetHttpNoPlay=true "$@")
newest() { ls -t "$OUT"/$1 | head -1; }

# 1. The player (its own package: com.animax.player).
"$FLUTTER" build apk --flavor player -t lib/main_player.dart \
  --dart-define=ANIMAX_PLAYER=true "${COMMON[@]}"
PLAYER=$(newest 'app-*player-release.apk')
mkdir -p dist
cp "$PLAYER" "dist/animax-player-$TAG.apk"

# 2. Bundle it so Animax installs it in one tap, then build Animax.
mkdir -p android/app/src/app/assets
cp "$PLAYER" android/app/src/app/assets/animax_player.apk
"$FLUTTER" build apk --flavor app -t lib/main.dart "${COMMON[@]}"
cp "$(newest 'app-*app-release.apk')" "dist/animax-$TAG.apk"
ls -la dist
