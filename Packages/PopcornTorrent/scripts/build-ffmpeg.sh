#!/bin/bash
# Builds FFmpeg.xcframework with only what the Remuxer target needs, under the LGPL 2.1.
# Usage: scripts/build-ffmpeg.sh <empty work folder>
set -euo pipefail
VERSION=9.0.3
SHA256=ca9648b3add91f598ae8fecdddc18d8e58adc210efff22fd14a3ed39664aa7da
PACKAGE=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1/src"
WORK=$(cd "$1" && pwd)

curl -sSfL "https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz" -o "$WORK/ffmpeg.tar.xz"
echo "$SHA256  $WORK/ffmpeg.tar.xz" | shasum -a 256 -c -
tar -xJf "$WORK/ffmpeg.tar.xz" -C "$WORK/src" --strip-components=1

build() { # name, sdk, target
    local sdk; sdk=$(xcrun --sdk "$2" --show-sdk-path)
    mkdir -p "$WORK/$1" && cd "$WORK/$1"
    # The library records this prefix, so it must not name a folder on this computer.
    "$WORK/src/configure" --prefix=/ffmpeg --enable-cross-compile --target-os=darwin --arch=arm64 \
        --cc="$(xcrun --sdk "$2" -f clang)" --extra-cflags="-target $3 -isysroot $sdk" --extra-ldflags="-target $3 -isysroot $sdk" \
        --disable-everything --disable-autodetect --enable-zlib --disable-programs --disable-doc --disable-debug --disable-network \
        --disable-avdevice --disable-avfilter --disable-swscale --enable-pic --enable-static --disable-shared \
        --enable-demuxer=matroska --enable-muxer=mp4 --enable-encoder=ac3 \
        --enable-decoder=dca,truehd,mlp,flac,opus,vorbis,mp3float,mp2float,pcm_s16le,pcm_s24le,aac,ac3,eac3 \
        --enable-parser=h264,hevc,aac,ac3,dca,mlp,flac,opus,vorbis,mpegaudio --enable-bsf=aac_adtstoasc,extract_extradata
    make -j8 install DESTDIR="$WORK/out/$1"
    libtool -static -o "$WORK/out/$1/libFFmpeg.a" "$WORK/out/$1"/ffmpeg/lib/*.a
}
build tvos appletvos arm64-apple-tvos18.0
build sim appletvsimulator arm64-apple-tvos18.0-simulator
build mac macosx arm64-apple-macos13.0

rm -rf "$PACKAGE/FFmpeg.xcframework"
xcodebuild -create-xcframework \
    -library "$WORK/out/tvos/libFFmpeg.a" -headers "$WORK/out/tvos/ffmpeg/include" \
    -library "$WORK/out/sim/libFFmpeg.a" -headers "$WORK/out/sim/ffmpeg/include" \
    -library "$WORK/out/mac/libFFmpeg.a" -headers "$WORK/out/mac/ffmpeg/include" \
    -output "$PACKAGE/FFmpeg.xcframework"
cp "$WORK/src/COPYING.LGPLv2.1" "$PACKAGE/FFmpeg.xcframework/"
