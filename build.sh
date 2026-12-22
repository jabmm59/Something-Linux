#!/usr/bin/env bash
set -Eeuo pipefail

# Something Linux v0.2 recovery build
# Run from the repository root: ./build.sh
WORKDIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$WORKDIR"
JOBS="${JOBS:-$(nproc)}"
# Bash 5.2 uses pre-C23 empty-parameter-list declarations.
# Keep the GNU userland sources on GNU C17 with newer GCC releases.
export CFLAGS="${CFLAGS:--g -O2} -std=gnu17"
ROOTFS="$WORKDIR/root"
SOURCES="$WORKDIR/sources"

LINUX_VER="7.4-rc7"
GLIBC_VER="2.41"
NCURSES_VER="6.5"
BASH_VER="5.2.37"
COREUTILS_VER="9.6"
UTIL_LINUX_VER="2.40.4"
NANO_VER="8.3"
IPROUTE2_VER="6.11.0"
OPENSSL_VER="3.4.0"
CURL_VER="8.11.1"

die() { echo "ERRO: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "Dependência ausente no host: $1"; }
fetch() {
    local url="$1" out="$2"
    if [[ ! -s "$out" ]]; then
        wget --https-only -O "$out.part" "$url"
        mv "$out.part" "$out"
    fi
}
extract() {
    local archive="$1" dest="$2"
    [[ -d "$dest" ]] || tar -xf "$archive" -C "$SOURCES"
}

for cmd in git wget tar make gcc g++ perl python3 pkg-config cpio gzip            grub-mkrescue xorriso ldconfig readelf ldd bc bison flex; do need "$cmd"; done

mkdir -p "$SOURCES"
echo "=== 1. Preparando rootfs ==="
rm -rf "$ROOTFS" "$WORKDIR/iso_staging" "$WORKDIR/iso_root"
mkdir -p "$ROOTFS"/{boot,proc,sys,dev,etc,run,tmp,root,home}
mkdir -p "$ROOTFS"/usr/{bin,sbin,lib,lib64,include,share}
mkdir -p "$ROOTFS/lib" "$ROOTFS/lib64"
ln -sfn usr/bin "$ROOTFS/bin"
ln -sfn usr/sbin "$ROOTFS/sbin"
# Keep /lib as a real directory while util-linux installs libmount there.
# A /lib -> /usr/lib symlink makes util-linux move a file onto itself.
ln -sfn usr/lib64 "$ROOTFS/lib64"
chmod 1777 "$ROOTFS/tmp"

echo "=== 2. Baixando fontes ==="
if [[ ! -d "$SOURCES/linux/.git" ]]; then
    rm -rf "$SOURCES/linux"
    git clone --depth 1 --branch "v$LINUX_VER" https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git "$SOURCES/linux"
fi
if [[ ! -d "$SOURCES/glibc-$GLIBC_VER/.git" ]]; then
    git clone --depth 1 --branch "release/$GLIBC_VER/master" https://sourceware.org/git/glibc.git "$SOURCES/glibc-$GLIBC_VER"
fi

fetch "https://ftp.gnu.org/gnu/ncurses/ncurses-$NCURSES_VER.tar.gz" "$SOURCES/ncurses-$NCURSES_VER.tar.gz"
fetch "https://ftp.gnu.org/gnu/bash/bash-$BASH_VER.tar.gz" "$SOURCES/bash-$BASH_VER.tar.gz"
fetch "https://ftp.gnu.org/gnu/coreutils/coreutils-$COREUTILS_VER.tar.xz" "$SOURCES/coreutils-$COREUTILS_VER.tar.xz"
fetch "https://www.kernel.org/pub/linux/utils/util-linux/v2.40/util-linux-$UTIL_LINUX_VER.tar.xz" "$SOURCES/util-linux-$UTIL_LINUX_VER.tar.xz"
fetch "https://www.nano-editor.org/dist/v8/nano-$NANO_VER.tar.xz" "$SOURCES/nano-$NANO_VER.tar.xz"
fetch "https://www.kernel.org/pub/linux/utils/net/iproute2/iproute2-$IPROUTE2_VER.tar.xz" "$SOURCES/iproute2-$IPROUTE2_VER.tar.xz"
fetch "https://www.openssl.org/source/openssl-$OPENSSL_VER.tar.gz" "$SOURCES/openssl-$OPENSSL_VER.tar.gz"
fetch "https://curl.se/download/curl-$CURL_VER.tar.xz" "$SOURCES/curl-$CURL_VER.tar.xz"

for spec in \
    "ncurses-$NCURSES_VER.tar.gz:ncurses-$NCURSES_VER" \
    "bash-$BASH_VER.tar.gz:bash-$BASH_VER" \
    "coreutils-$COREUTILS_VER.tar.xz:coreutils-$COREUTILS_VER" \
    "util-linux-$UTIL_LINUX_VER.tar.xz:util-linux-$UTIL_LINUX_VER" \
    "nano-$NANO_VER.tar.xz:nano-$NANO_VER" \
    "iproute2-$IPROUTE2_VER.tar.xz:iproute2-$IPROUTE2_VER" \
    "openssl-$OPENSSL_VER.tar.gz:openssl-$OPENSSL_VER" \
    "curl-$CURL_VER.tar.xz:curl-$CURL_VER"; do
    archive="${spec%%:*}"; dir="${spec#*:}"
    extract "$SOURCES/$archive" "$SOURCES/$dir"
done

echo "=== 3. Compilando kernel ==="
[[ -s "$WORKDIR/kernel.config" ]] || die "kernel.config não encontrado"
[[ -s "$WORKDIR/configs/init" ]] || die "configs/init não encontrado"
cp "$WORKDIR/kernel.config" "$SOURCES/linux/.config"
make -C "$SOURCES/linux" olddefconfig
grep -q '^CONFIG_INET=y' "$SOURCES/linux/.config" || die "Kernel sem IPv4 (CONFIG_INET)"
grep -q '^CONFIG_E1000=y' "$SOURCES/linux/.config" || die "Kernel sem driver e1000 (CONFIG_E1000)"
make -C "$SOURCES/linux" -j"$JOBS"
install -Dm644 "$SOURCES/linux/arch/x86/boot/bzImage" "$ROOTFS/boot/vmlinuz-lfn"
make -C "$SOURCES/linux" headers_install ARCH=x86_64 INSTALL_HDR_PATH="$ROOTFS/usr"

echo "=== 4. Compilando glibc ==="
mkdir -p "$SOURCES/glibc-$GLIBC_VER/build"
(
  cd "$SOURCES/glibc-$GLIBC_VER/build"
  ../configure --prefix=/usr --with-headers="$ROOTFS/usr/include" --disable-werror
  make -j"$JOBS"
  make DESTDIR="$ROOTFS" install
)

build_autotools() {
    local dir="$1"; shift
    (
      cd "$SOURCES/$dir"
      ./configure --prefix=/usr "$@"
      make -j"$JOBS"
      make DESTDIR="$ROOTFS" install
    )
}

echo "=== 5. Ncurses ==="
build_autotools "ncurses-$NCURSES_VER" --with-shared --without-debug --without-normal --without-cxx-binding --enable-widec
ln -sfn libncursesw.so "$ROOTFS/usr/lib/libncurses.so"

echo "=== 6. Bash ==="
build_autotools "bash-$BASH_VER" --without-bash-malloc --with-installed-readline=no
ln -sfn bash "$ROOTFS/usr/bin/sh"

echo "=== 7. Coreutils ==="
build_autotools "coreutils-$COREUTILS_VER" --enable-no-install-program=kill,uptime

echo "=== 8. Util-linux ==="
(
  cd "$SOURCES/util-linux-$UTIL_LINUX_VER"
  ./configure --prefix=/usr --disable-all-programs --enable-mount --enable-libmount \
    --enable-libblkid --enable-libuuid --enable-agetty \\
    --disable-makeinstall-chown --disable-makeinstall-setuid
  make -j"$JOBS"
  make DESTDIR="$ROOTFS" install
)

echo "=== 9. iproute2 (ip/ss) ==="
(
  cd "$SOURCES/iproute2-$IPROUTE2_VER"
  ./configure
  make -j"$JOBS" PREFIX=/usr SBINDIR=/usr/sbin
  make DESTDIR="$ROOTFS" PREFIX=/usr SBINDIR=/usr/sbin install
)

echo "=== 10. OpenSSL ==="
(
  cd "$SOURCES/openssl-$OPENSSL_VER"
  ./Configure linux-x86_64 shared --prefix=/usr --openssldir=/etc/ssl
  make -j"$JOBS"
  make DESTDIR="$ROOTFS" install_sw
)

echo "=== 11. Curl com HTTPS/OpenSSL ==="
(
  cd "$SOURCES/curl-$CURL_VER"
  PKG_CONFIG_PATH="$ROOTFS/usr/lib/pkgconfig:$ROOTFS/usr/lib64/pkgconfig" \
  CPPFLAGS="-I$ROOTFS/usr/include" LDFLAGS="-L$ROOTFS/usr/lib -L$ROOTFS/usr/lib64 -Wl,-rpath-link,$ROOTFS/usr/lib -Wl,-rpath-link,$ROOTFS/usr/lib64" \
    ./configure --prefix=/usr --with-openssl="$ROOTFS/usr" --disable-static
  make -j"$JOBS"
  make DESTDIR="$ROOTFS" install
)

echo "=== 12. Nano ==="
build_autotools "nano-$NANO_VER" --enable-utf8

echo "=== 13. Instalando init e resolv.conf ==="
install -Dm755 "$WORKDIR/configs/init" "$ROOTFS/sbin/init"
printf 'nameserver 10.0.2.3\n' > "$ROOTFS/etc/resolv.conf"
: > "$ROOTFS/etc/hosts"

echo "=== 14. Reunindo bibliotecas do runtime do host ==="
# Binaries above are built with the host toolchain. Include their ELF runtime
# dependencies so the recovery image can start; never silently ignore failures.
while IFS= read -r -d '' bin; do
    [[ -x "$bin" && ! -L "$bin" ]] || continue
    while IFS= read -r lib; do
        [[ -f "$lib" ]] || continue
        install -Dm755 "$lib" "$ROOTFS/usr/lib64/$(basename "$lib")"
    done < <(ldd "$bin" 2>/dev/null | awk '/=> \/|^[[:space:]]*\// {for (i=1;i<=NF;i++) if ($i ~ /^\//) {print $i; break}}' | sort -u)
    interp="$(readelf -l "$bin" 2>/dev/null | sed -n 's/.*interpreter: \(.*\)]/\1/p')"
    if [[ -n "$interp" && -f "$interp" ]]; then
        install -Dm755 "$interp" "$ROOTFS/usr/lib64/$(basename "$interp")"
    fi
done < <(find "$ROOTFS/usr/bin" "$ROOTFS/usr/sbin" -type f -print0)

# Keep the host loader/libc pair consistent with host-linked userland binaries.
for lib in /usr/lib/libc.so.6 /usr/lib/libm.so.6 /usr/lib/ld-linux-x86-64.so.2; do
    [[ -f "$lib" ]] && install -Dm755 "$lib" "$ROOTFS/usr/lib64/$(basename "$lib")"
done
ldconfig -r "$ROOTFS" /lib64 /usr/lib64 /usr/lib || true

echo "=== 15. Gerando initramfs e ISO ==="
mkdir -p "$WORKDIR/iso_staging" "$WORKDIR/iso_root/boot/grub"
cp -a "$ROOTFS/." "$WORKDIR/iso_staging/"
rm -f "$WORKDIR/iso_staging/boot/vmlinuz-lfn"
ln -sfn sbin/init "$WORKDIR/iso_staging/init"
(
  cd "$WORKDIR/iso_staging"
  find . -print0 | cpio --null -o --format=newc | gzip -9 > "$WORKDIR/iso_root/boot/initramfs.img"
)
install -Dm644 "$ROOTFS/boot/vmlinuz-lfn" "$WORKDIR/iso_root/boot/vmlinuz-lfn"
cat > "$WORKDIR/iso_root/boot/grub/grub.cfg" <<'GRUB'
set timeout=3
set default=0
menuentry "Something Linux (Live ISO)" {
    linux /boot/vmlinuz-lfn
    initrd /boot/initramfs.img
}
GRUB
grub-mkrescue -o "$WORKDIR/something-linux.iso" "$WORKDIR/iso_root"
echo "=== Concluído: $WORKDIR/something-linux.iso ==="
