#!/bin/bash
# Build FFmpeg and Git for the installer, for macOS 14 and later, from the exact sources named here.
# Homebrew's copies only run on the macOS version of the Mac that installed it.
# Usage: scripts/build_media.sh arm64|x86_64
set -euo pipefail
cd "$(dirname "$0")/.."
arch="${1:-}"
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || { echo "usage: scripts/build_media.sh arm64|x86_64" >&2; exit 2; }
home="$PWD/.build/media"
sources="$home/sources"
out="$home/$arch"
work="$home/work-$arch"
recipe=$(shasum -a 256 "$0" | awk '{print $1}')
if [[ -f "$out/recipe" && "$(cat "$out/recipe")" == "$recipe" ]]; then echo "$out"; exit 0; fi
mkdir -p "$sources" "$home/tools"

# The installer ships these same files, so anyone can rebuild the tools it contains.
fetch() {
  local file="$sources/$1"
  [[ -f "$file" ]] || curl -fL --retry 3 -o "$file" "$3"
  echo "$2  $file" | shasum -a 256 --check --quiet -
}
fetch ffmpeg-9.1.tar.xz 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 \
  https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
fetch x264-b35605a.tar.bz2 6eeb82934e69fd51e043bd8c5b0d152839638d1ce7aa4eea65a3fedcf83ff224 \
  https://code.videolan.org/videolan/x264/-/archive/b35605ace3ddf7c1a5d67a2eb553f034aef41d55/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2
fetch dav1d-1.5.5.tar.xz ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e \
  https://downloads.videolan.org/pub/videolan/dav1d/1.5.5/dav1d-1.5.5.tar.xz
fetch lame-4.0.tar.gz 3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb \
  https://downloads.sourceforge.net/project/lame/lame/4.0/lame-4.0.tar.gz
fetch git-2.56.1.tar.xz f0b0bf89264b9bd2e1c640363e7529643989da76281600473c50745cd34a607f \
  https://mirrors.edge.kernel.org/pub/software/scm/git/git-2.56.1.tar.xz

# Build helpers. None of them end up in the installer.
if [[ ! -x "$home/tools/bin/meson" ]]; then
  ../.venv/bin/python -m venv "$home/tools"
  "$home/tools/bin/pip" -q install meson ninja
fi
export PATH="$home/tools/bin:/usr/bin:/bin:/usr/sbin:/sbin"
if [[ "$arch" == x86_64 && ! -x "$home/tools/bin/nasm" ]]; then
  nasm="$home/tools/nasm-2.16.03"
  [[ -f "$nasm.tar.xz" ]] || curl -fL --retry 3 -o "$nasm.tar.xz" https://www.nasm.us/pub/nasm/releasebuilds/2.16.03/nasm-2.16.03.tar.xz
  echo "1412a1c760bbd05db026b6c0d1657affd6631cd0a63cddb6f73cc6d4aa616148  $nasm.tar.xz" | shasum -a 256 --check --quiet -
  mkdir -p "$nasm"
  tar xf "$nasm.tar.xz" -C "$nasm" --strip-components 1
  (cd "$nasm"; ./configure; make -j8 nasm; cp nasm "$home/tools/bin/") > "$home/nasm.log" 2>&1
fi

mkdir -p "$work" "$out"
export MACOSX_DEPLOYMENT_TARGET=14.0
export PKG_CONFIG_LIBDIR="$work/deps/lib/pkgconfig"
export PKG_CONFIG=$(PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" command -v pkg-config)
flags="-arch $arch -mmacosx-version-min=14.0"
host=$([[ "$arch" == arm64 ]] && echo aarch64-apple-darwin || echo x86_64-apple-darwin)
jobs=$(sysctl -n hw.ncpu)
unpack() { mkdir -p "$work/$1"; tar xf "$sources/$2" -C "$work/$1" --strip-components 1; }

log="$home/$arch.log"
exec 3>&1 4>&2 > "$log" 2>&1
trap 'tail -30 "$log" >&4' ERR

unpack x264 x264-b35605a.tar.bz2
(cd "$work/x264"; ./configure --host="$host" --prefix="$work/deps" --enable-static --enable-pic \
    --disable-cli --disable-lsmash --disable-swscale --disable-ffms --disable-opencl --disable-avs \
    --extra-cflags="$flags" --extra-asflags="$([[ $arch == arm64 ]] && echo "$flags")" --extra-ldflags="$flags"
  make -j"$jobs"; make install)

unpack lame lame-4.0.tar.gz
(cd "$work/lame"; CFLAGS="$flags -O2" LDFLAGS="$flags" ./configure --host="$host" --prefix="$work/deps" \
    --disable-shared --enable-static --disable-frontend --disable-decoder --disable-gtktest
  make -j"$jobs"; make install)

unpack dav1d dav1d-1.5.5.tar.xz
cat > "$work/cross.ini" <<EOF
[binaries]
c = ['clang', '-arch', '$arch']
ar = 'ar'
strip = 'strip'
nasm = 'nasm'
[host_machine]
system = 'darwin'
cpu_family = '$([[ $arch == arm64 ]] && echo aarch64 || echo x86_64)'
cpu = '$([[ $arch == arm64 ]] && echo aarch64 || echo x86_64)'
endian = 'little'
EOF
(cd "$work/dav1d"; meson setup --wipe build --cross-file "$work/cross.ini" --prefix "$work/deps" --libdir lib \
    --buildtype release --default-library static -Denable_tools=false -Denable_tests=false
  ninja -C build install)

unpack ffmpeg ffmpeg-9.1.tar.xz
# Only what is named here goes in. Nothing is picked up from this Mac by accident.
(cd "$work/ffmpeg"; ./configure --prefix="$out" --arch="$arch" --target-os=darwin --enable-cross-compile --cc=clang \
    --pkg-config="$PKG_CONFIG" --pkg-config-flags=--static \
    --extra-cflags="$flags -I$work/deps/include" --extra-ldflags="$flags -L$work/deps/lib" --extra-libs=-liconv \
    --disable-autodetect --disable-doc --disable-debug --disable-ffplay --disable-shared --enable-static \
    --enable-gpl --enable-version3 --enable-libx264 --enable-libmp3lame --enable-libdav1d \
    --enable-videotoolbox --enable-audiotoolbox --enable-avfoundation --enable-coreimage \
    --enable-zlib --enable-bzlib --enable-iconv --enable-securetransport
  make -j"$jobs"; make install-progs)

unpack git git-2.56.1.tar.xz
# One program with no helpers. Rail only keeps local history with it.
(cd "$work/git"; make -j"$jobs" git prefix=/usr/local CC="clang -arch $arch" HOST_CPU="$arch" CFLAGS="-O2 $flags" LDFLAGS="$flags" \
    NO_OPENSSL=1 NO_CURL=1 NO_EXPAT=1 NO_GETTEXT=1 NO_PERL=1 NO_PYTHON=1 NO_TCLTK=1 NO_RUST=1 NO_FINK=1 NO_DARWIN_PORTS=1 NO_HOMEBREW=1
  cp git "$out/bin/git")

mkdir -p "$out/licenses"/{ffmpeg,x264,dav1d,lame,git}
cp "$work/ffmpeg"/{LICENSE.md,COPYING.GPLv2,COPYING.GPLv3,COPYING.LGPLv2.1,COPYING.LGPLv3} "$out/licenses/ffmpeg/"
cp "$work/x264"/{COPYING,AUTHORS} "$out/licenses/x264/"
cp "$work/dav1d/COPYING" "$out/licenses/dav1d/"
cp "$work/lame/COPYING" "$out/licenses/lame/"
cp "$work/git/COPYING" "$out/licenses/git/"
echo "$recipe" > "$out/recipe"
echo "$out" >&3
