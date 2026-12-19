#!/usr/bin/env bash
set -euo pipefail

JOBS=$(nproc)
WORKDIR="$PWD"
ROOTFS="$WORKDIR/root"
GLIBC_VER="2.41"
NCURSES_VER="6.5"
BASH_VER="5.2.37"
COREUTILS_VER="9.6"
UTIL_LINUX_VER="2.40.4"
NANO_VER="8.3"

GNU_MIRROR="https://gnu.org"
KERNEL_MIRROR="https://kernel.org"
NANO_MIRROR="https://nano-editor.org"

echo "=== 1. Preparando estrutura de diretórios ==="
rm -rf "$ROOTFS" "$WORKDIR/iso_staging" "$WORKDIR/iso_root"
mkdir -p "$ROOTFS"/{boot,proc,sys,dev,etc,usr/{lib,lib64,bin,sbin}}
ln -sf usr/lib "$ROOTFS/lib"
ln -sf usr/lib64 "$ROOTFS/lib64"
ln -sf usr/bin "$ROOTFS/bin"
ln -sf usr/sbin "$ROOTFS/sbin"

echo "=== 2. Baixando códigos-fonte ==="
[ -d linux ] || git clone --depth 1 https://kernel.org linux
[ -d "glibc-$GLIBC_VER" ] || git clone --depth 1 --branch "release/$GLIBC_VER/master" https://sourceware.org "glibc-$GLIBC_VER"

wget -nc "$GNU_MIRROR/ncurses/ncurses-$NCURSES_VER.tar.gz"
wget -nc "$GNU_MIRROR/bash/bash-$BASH_VER.tar.gz"
wget -nc "$GNU_MIRROR/coreutils/coreutils-$COREUTILS_VER.tar.xz"
wget -nc "$KERNEL_MIRROR/pub/linux/utils/util-linux/v2.40/util-linux-$UTIL_LINUX_VER.tar.xz"
wget -nc "$NANO_MIRROR/dist/v8/nano-$NANO_VER.tar.xz"

echo "=== 3. Compilando o Kernel Linux ==="
cp "$WORKDIR/kernel.config" "$WORKDIR/linux/.config"
make -C "$WORKDIR/linux" olddefconfig
make -C "$WORKDIR/linux" -j"$JOBS"
cp "$WORKDIR/linux/arch/x86/boot/bzImage" "$ROOTFS/boot/vmlinuz-lfn"
make -C "$WORKDIR/linux" headers_install ARCH=x86_64 INSTALL_HDR_PATH="$ROOTFS/usr"

echo "=== 4. Compilando Glibc ==="
mkdir -p "$WORKDIR/glibc-$GLIBC_VER/build"
pushd "$WORKDIR/glibc-$GLIBC_VER/build"
../configure --prefix=/usr --with-headers="$ROOTFS/usr/include" --disable-werror
make -j"$JOBS"
make DESTDIR="$ROOTFS" install
popd

echo "=== 5. Compilando Ncurses ==="
[ -d "ncurses-$NCURSES_VER" ] || tar -xf "ncurses-$NCURSES_VER.tar.gz"
pushd "ncurses-$NCURSES_VER"
./configure --prefix=/usr --with-shared --without-debug --without-normal --without-cxx-binding --enable-widec
make -j"$JOBS"
make DESTDIR="$ROOTFS" install
ln -sf libncursesw.so "$ROOTFS/usr/lib/libncurses.so"
popd

echo "=== 6. Compilando Bash ==="
[ -d "bash-$BASH_VER" ] || tar -xf "bash-$BASH_VER.tar.gz"
pushd "bash-$BASH_VER"
./configure --prefix=/usr --without-bash-malloc --with-installed-readline=no CFLAGS="-O2 -std=gnu17"
make -j"$JOBS"
make DESTDIR="$ROOTFS" install
ln -sf bash "$ROOTFS/usr/bin/sh"
popd

echo "=== 7. Compilando Coreutils ==="
[ -d "coreutils-$COREUTILS_VER" ] || tar -xf "coreutils-$COREUTILS_VER.tar.xz"
pushd "coreutils-$COREUTILS_VER"
./configure --prefix=/usr --enable-no-install-program=kill,uptime CFLAGS="-O2 -std=gnu17"
make -j"$JOBS"
make DESTDIR="$ROOTFS" install
popd

echo "=== 8. Compilando Util-linux ==="
[ -d "util-linux-$UTIL_LINUX_VER" ] || tar -xf "util-linux-$UTIL_LINUX_VER.tar.xz"
pushd "util-linux-$UTIL_LINUX_VER"
./configure --prefix=/usr --disable-all-programs --enable-mount --enable-libmount --enable-libblkid --enable-libuuid --enable-agetty
make -j"$JOBS"
make DESTDIR="$ROOTFS" install || true
cd "$ROOTFS/usr/lib"
ln -sf libuuid.so.1.3.0 libuuid.so
ln -sf libblkid.so.1.1.0 libblkid.so
ln -sf libmount.so.1.1.0 libmount.so
popd

echo "=== 9. Compilando Nano ==="
[ -d "nano-$NANO_VER" ] || tar -xf "nano-$NANO_VER.tar.xz"
pushd "nano-$NANO_VER"
./configure --prefix=/usr
make -j"$JOBS"
make DESTDIR="$ROOTFS" install
popd

echo "=== 10. Configurando /sbin/init e dependências ==="
cp "$WORKDIR/configs/init" "$ROOTFS/sbin/init"
chmod +x "$ROOTFS/sbin/init"

for bin in "$ROOTFS"/usr/bin/* "$ROOTFS"/usr/sbin/*; do
    if [ -f "$bin" ]; then
        for lib in $(ldd "$bin" 2>/dev/null | awk "/=>/ {print \$3}"); do
            cp -Ln "$lib" "$ROOTFS/usr/lib64/" 2>/dev/null || true
        done
    fi
done
cp -L /usr/lib/libc.so.6 /usr/lib/libm.so.6 /usr/lib/ld-linux-x86-64.so.2 "$ROOTFS/usr/lib64/"
ldconfig -r "$ROOTFS" /lib64 /usr/lib64 /usr/lib

echo "=== 11. Gerando Live ISO (something-linux.iso) ==="
mkdir -p "$WORKDIR/iso_staging" "$WORKDIR/iso_root/boot/grub"
cp -a "$ROOTFS/." "$WORKDIR/iso_staging/"
cp "$ROOTFS/boot/vmlinuz-lfn" "$WORKDIR/iso_root/boot/vmlinuz-lfn"
rm -rf "$WORKDIR/iso_staging/boot/"*
ln -sf sbin/init "$WORKDIR/iso_staging/init"

(cd "$WORKDIR/iso_staging" && find . -print0 | cpio --null -ov --format=newc | gzip -9 > "$WORKDIR/iso_root/boot/initramfs.img")

printf "set timeout=3
set default=0

menuentry "Something Linux (Live ISO)" {
    linux /boot/vmlinuz-lfn
    initrd /boot/initramfs.img
}
" > "$WORKDIR/iso_root/boot/grub/grub.cfg"

grub-mkrescue -o "$WORKDIR/something-linux.iso" "$WORKDIR/iso_root"
echo "=== Concluído! ISO gerada em: $WORKDIR/something-linux.iso ==="
