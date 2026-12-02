#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

app="$1"
root="$(cd "$(dirname "$0")/.." && pwd)"
rev=924694251d9e0f18e5d86bbd06aa3ab5f870002d
base="https://raw.githubusercontent.com/antirez/qwen-asr/$rev"
cache="$root/.build/qwen-native/$rev"
mkdir -p "$cache" "$app/Contents/Frameworks" "$app/Contents/Resources/Licenses"
cd "$cache"
sources=(qwen_asr.c qwen_asr_{audio,decoder,encoder,kernels,kernels_avx,kernels_generic,kernels_neon,safetensors,tokenizer}.c)
headers=(qwen_asr.h qwen_asr_{audio,cuda,kernels,kernels_impl,rocm,safetensors,tokenizer}.h)
expected=bde3edd52ebe7b1a909f7351d300e66f596145d641291745aee36b054c572b3a
source_digest() { cat LICENSE "${sources[@]}" "${headers[@]}" | shasum -a 256 | cut -d ' ' -f 1; }
if [[ "$(source_digest 2>/dev/null || true)" != "$expected" ]]; then
    printf '%s\n' LICENSE "${sources[@]}" "${headers[@]}" | xargs -P 4 -n 1 /bin/bash -ec '
        file="$2"
        temp="$(mktemp "./$file.XXXXXX")"
        curl -qfsSL --proto "=https" --retry 2 --max-time 90 "$1/$file" -o "$temp"
        mv "$temp" "$file"
    ' fetch "$base"
fi
[[ "$(source_digest)" == "$expected" ]] || { echo "Qwen 运行库源码校验失败" >&2; exit 1; }
license_sha=a44a6081c73ad75f0255bb2bb5cab74ef1829565a895a24e53a4f11290ab7655
if ! echo "$license_sha  model-LICENSE" | shasum -a 256 -c --status 2>/dev/null; then
    license_temp="$(mktemp ./model-LICENSE.XXXXXX)"
    curl -qfsSL --proto '=https' --retry 2 --max-time 90 \
        https://raw.githubusercontent.com/QwenLM/Qwen3-ASR/7c6daf77a2421100f5fb066495372c00129d39ff/LICENSE -o "$license_temp"
    echo "$license_sha  $license_temp" | shasum -a 256 -c --status
    mv "$license_temp" model-LICENSE
fi
native_build="$(mktemp -d -t qwen-dictation)"
trap 'rm -rf "$native_build"' EXIT
cp "${sources[@]}" "${headers[@]}" "$native_build/"
cd "$native_build"
patch -s -F 0 -p1 < "$root/Native/qwen-asr.patch"
xcrun clang -target arm64-apple-macosx14.0 -mcpu=apple-m1 -O3 -ffast-math -DUSE_BLAS -DACCELERATE_NEW_LAPACK -I"$root/Native" \
    -dynamiclib -install_name @rpath/libQwenASR.dylib -framework Accelerate "${sources[@]}" \
    -o "$app/Contents/Frameworks/libQwenASR.dylib"
cp "$cache/LICENSE" "$app/Contents/Resources/Licenses/qwen-asr-MIT.txt"
cp "$cache/model-LICENSE" "$app/Contents/Resources/Licenses/Qwen3-ASR-Apache-2.0.txt"
