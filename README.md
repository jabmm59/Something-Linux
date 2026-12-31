# Something Linux

A minimal, bootable x86_64 Linux distribution built from source following the Linux From Nothing approach.

## Components (v0.1)
- **Kernel:** Linux 7.4-rc7 (custom minimal `tinyconfig` with TTY, ext4, PCI, ATA/SCSI, and initramfs support)
- **C Library:** GNU C Library (glibc 2.41)
- **Userland:** GNU Bash 5.2, GNU Coreutils 9.6, Ncurses 6.5, Util-linux 2.40, GNU Nano 8.3
- **Bootloader:** GRUB2 (Live ISO / RAM boot)

## Host Dependencies (Arch Linux)
```bash
sudo pacman -S --needed base-devel git wget bc bison flex cpio grub libisoburn mtools qemu-full
```

## Building from Scratch
```bash
git clone https://github.com/jabmm59/Something-Linux
cd Something-Linux
./build.sh
```

## Running in QEMU
```bash
qemu-system-x86_64 -enable-kvm -cpu host -cdrom something-linux.iso -m 1G
```
