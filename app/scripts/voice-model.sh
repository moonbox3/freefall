#!/bin/sh
# Pin the model independently of the runtime. Never fetch weights on app startup.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="${1:-$root/.native/models}"
mkdir -p "$dest"
name=cohere-transcribe-2.0-nano-Q8_0.gguf
hash=2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89
if [ -f "$dest/$name" ]; then
    echo "$hash  $dest/$name" | shasum -a 256 -c -
    exit 0
fi
tmp=$(mktemp "$dest/.voice.XXXXXX")
trap 'rm -f "$tmp"' EXIT
curl -fsSL --proto '=https' --retry 2 --max-time 600 -o "$tmp" \
    "https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/e964315c3683c5c767418452ccce0819f455ac11/$name"
echo "$hash  $tmp" | shasum -a 256 -c -
mv "$tmp" "$dest/$name"
