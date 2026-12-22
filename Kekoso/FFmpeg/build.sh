#!/bin/sh
# Отдельный процесс для чтения локальных файлов. В Xcode попадает только
# исполняемый файл с системными зависимостями и уведомление о лицензии.
set -eu
dest=$(cd "$(dirname "$0")" && pwd)
version=8.1.2
sha256=464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c
url="https://ffmpeg.org/releases/ffmpeg-$version.tar.xz"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
curl --fail --silent --show-error --location --proto '=https' --retry 2 "$url" -o source.tar.xz
echo "$sha256  source.tar.xz" | shasum -a 256 -c -
tar xf source.tar.xz
cd "ffmpeg-$version"
export MACOSX_DEPLOYMENT_TARGET=14.4
./configure --disable-everything --disable-autodetect --disable-network \
    --disable-doc --disable-debug --disable-avdevice --disable-ffprobe \
    --disable-swscale --disable-shared --enable-static --enable-ffmpeg \
    --enable-protocol=file --enable-demuxer=matroska,avi,asf,flac,ogg \
    --enable-parser=aac,aac_latm,ac3,dca,flac,mpegaudio,opus,vorbis \
    --enable-decoder=opus,vorbis,flac,aac,aac_latm,alac,mp1,mp2,mp3,ac3,eac3,dca,truehd \
    --enable-decoder=wmav1,wmav2,wmapro,wmalossless,wmavoice,adpcm_ima_wav,adpcm_ms \
    --enable-decoder=pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_f64le,pcm_u8,pcm_mulaw,pcm_alaw \
    --enable-filter=aresample,aformat,anull --enable-encoder=pcm_s16le --enable-muxer=wav
make -j 4 ffmpeg
if otool -L ffmpeg | tail -n +2 | grep -Ev '^[[:space:]]+/(usr/lib|System/Library)/'; then
    echo 'У FFmpeg есть несистемные зависимости.' >&2
    exit 1
fi
install -m 755 ffmpeg "$dest/ffmpeg"
{
    printf 'FFmpeg %s (unmodified)\nSource: %s\n\n' "$version" "$url"
    cat COPYING.LGPLv2.1
} > "$dest/FFmpeg-LICENSE.txt"
