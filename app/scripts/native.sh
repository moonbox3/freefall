#!/bin/sh
# Source from a build or test script before invoking SwiftPM.
set -eu
APP_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${FREEFALL_RUST:-0}" = 1 ]; then
    cargo build --manifest-path "$APP_ROOT/../clients/Cargo.toml" --locked --release -p freefall-runtime
fi
if [ "${FREEFALL_RTC:-0}" = 1 ]; then
    vendor="$APP_ROOT/.native"
    mkdir -p "$vendor"
    archive="$vendor/WebRTC-M158.xcframework.zip"
    checksum=dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912
    if [ ! -f "$archive" ]; then
        curl --fail --location --proto '=https' --retry 2 -o "$archive.part" \
            https://github.com/stasel/WebRTC/releases/download/158.0.0/WebRTC-M158.xcframework.zip
        mv "$archive.part" "$archive"
    fi
    echo "$checksum  $archive" | shasum -a 256 -c -
    if [ ! -d "$vendor/M158" ]; then
        staging=$(mktemp -d "$vendor/unpack.XXXXXX")
        ditto -x -k "$archive" "$staging"
        mv "$staging" "$vendor/M158"
    fi

    speech="$vendor/ff-transcribe-060.zip"
    if [ ! -f "$speech" ]; then
        curl -fsSL --proto '=https' --retry 2 -o "$speech.part" \
          https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip
        mv "$speech.part" "$speech"
    fi
    echo "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd  $speech" | shasum -a 256 -c -
    if [ ! -d "$vendor/transcribe" ]; then
        staging=$(mktemp -d "$vendor/speech.XXXXXX")
        ditto -x -k "$speech" "$staging"
        mv "$staging" "$vendor/transcribe"
    fi
fi
