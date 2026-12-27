#!/bin/zsh
# Puts the free tools for the jobs on the old Mac: ffmpeg, whisper.cpp and a speech model (about 600 MB).
# Needs cmake and git on the new Mac. Usage: ./herramientas.sh user@old-mac.local
set -euo pipefail
old=${1:?"usage: ./herramientas.sh user@old-mac.local"}
work=$(mktemp -d)
cd $work
curl -sSfL -o ffmpeg.zip https://evermeet.cx/ffmpeg/ffmpeg-9.1.zip && unzip -q ffmpeg.zip
git clone -q --depth 1 https://github.com/ggml-org/whisper.cpp src
cmake -S src -B out -DCMAKE_BUILD_TYPE=Release -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
  -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=10.15 -DBUILD_SHARED_LIBS=OFF \
  -DGGML_NATIVE=OFF -DGGML_AVX=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_METAL=OFF -DGGML_BLAS=OFF \
  -DGGML_OPENMP=OFF -DWHISPER_BUILD_TESTS=OFF >/dev/null
cmake --build out -j --target whisper-cli >/dev/null
cp out/bin/whisper-cli .
curl -sSfL -o ggml-small.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin
dir='Library/Application Support/imac-pantalla/tools'
tar -cf - ffmpeg whisper-cli ggml-small.bin | ssh $old "mkdir -p '$dir' && tar -xf - -C '$dir'"
rm -rf $work
echo "Listo."
