# Something-Linux Build System

This repository contains the build scripts and configuration for Something-Linux, a minimal Linux distribution built from scratch.

## Overview

The build system creates a minimal Linux system including:
- Custom kernel configuration
- BusyBox userland
- firmware blobs
- Initramfs
- SquashFS root filesystem
- Bootable ISO image

## Build Process

Run `sudo ./something-linux.sh` to build the complete system. The script uses a step-based approach with caching to avoid recompiling unchanged components.

## Prerequisites

- Root privileges (sudo)
- Ubuntu/Debian-based system or container
- Approximately 20GB disk space
- Network access for downloading sources

## Output

The build produces:
- `build/something-linux.iso` - Bootable ISO image
- `build/root/` - Root filesystem image
- `build/initramfs/` - Initramfs cpio archive
- `build/linux/` - Kernel source
- `build/busybox-*/` - BusyBox source and build

## Configuration

Key configuration files:
- `something-linux.sh` - Main build script
- `.build-state/` - Build state tracking

## Contributing

See `check-comp.sh` for build status checking and `check-errors.sh` for error diagnosis.

## License

Refer to individual project licenses (GPLv2 for kernel, etc.).