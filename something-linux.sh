#!/bin/bash
# Something-Linux: kernel mínimo + BusyBox + iwd, gera ISO bootável.
# Inspiração: Maple Circuit - Linux From Nothing
# https://maplecircuit.dev/others/lfn/linux-from-nothing.html
# Uso: sudo ./something-linux.sh   (use --force / -f para ignorar o cache e reconstruir tudo)

set -eo pipefail

# -----------------------------------------------------------------------------
# Cores (desativadas quando stdout não é um terminal)
# -----------------------------------------------------------------------------
if [ -t 1 ]; then
  USE_COLOR=1
  RESET='\033[0m'
  BOLD='\033[1m'
  DIM='\033[2m'
  RED='\033[31m'
  GREEN='\033[32m'
  YELLOW='\033[33m'
  BLUE='\033[34m'
  MAGENTA='\033[35m'
  CYAN='\033[36m'
else
  USE_COLOR=0
  RESET='' BOLD='' DIM='' RED='' GREEN='' YELLOW='' BLUE='' MAGENTA='' CYAN=''
fi

# -----------------------------------------------------------------------------
# Caminhos e ambiente
# -----------------------------------------------------------------------------
ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
W="$ROOT_DIR/build"
S="$W/root"
I="$W/iso"
IR="$W/initramfs"
STATE="$W/.build-state"
LOG="$W/build.log"
FORCE=0

if [ "${1:-}" = "--force" ] || [ "${1:-}" = "-f" ]; then
  FORCE=1
  rm -rf "$STATE"
fi

mkdir -p "$W" "$STATE"

# -----------------------------------------------------------------------------
# Funções de log / visual (escrevem no terminal e no log)
# -----------------------------------------------------------------------------
log()   { printf '%b%s%b\n' "$DIM" "${*}" "$RESET"; }
step()  { printf '\n%b=== %s ===%b\n' "$CYAN$BOLD" "${*}" "$RESET"; }
ok()    { printf ' %b[OK]%b %s\n' "$GREEN" "$RESET" "${*}"; }
info()  { printf ' %b>>%b %s\n' "$BLUE" "$RESET" "${*}"; }
warn()  { printf ' %b[AVISO]%b %s\n' "$YELLOW" "$RESET" "${*}"; }
err()   { printf ' %b[ERRO]%b %s\n' "$RED" "$RESET" "${*}" >&2; }

die() {
  err "$1"
  err "Log completo: $LOG"
  err "Para diagnosticar, rode: ./check-errors.sh"
  exit 1
}

# -----------------------------------------------------------------------------
# Controle de etapas já compiladas (pular recompilação desnecessária)
# -----------------------------------------------------------------------------
# Retorna 0 (verdadeiro = pular) se a etapa já foi concluída e os inputs não mudaram.
# Uso: etapa_concluida <nome> <arquivo_saida> [arquivos_entrada...]
etapa_concluida() {
  [ "$FORCE" = 1 ] && return 1
  local nome="$1" saida="$2"; shift 2
  local stamp="$STATE/$nome.stamp"
  local hash="$STATE/$nome.hash"
  local atual="" src
  for src in "$@"; do
    [ -f "$src" ] && atual+="$(md5sum "$src" 2>/dev/null | cut -d' ' -f1)"
  done
  atual="$(printf '%s' "$atual" | md5sum | cut -d' ' -f1)"
  if [ -f "$stamp" ] && [ -f "$hash" ] && [ -e "$saida" ]; then
    local anterior; anterior="$(cat "$hash" 2>/dev/null)"
    [ "$anterior" = "$atual" ] && return 0
  fi
  return 1
}

# Marca uma etapa como concluída, gravando o hash dos inputs.
# Uso: marcar_concluida <nome> [arquivos_entrada...]
marcar_concluida() {
  local nome="$1"; shift
  local stamp="$STATE/$nome.stamp"
  local hash="$STATE/$nome.hash"
  local atual="" src
  for src in "$@"; do
    [ -f "$src" ] && atual+="$(md5sum "$src" 2>/dev/null | cut -d' ' -f1)"
  done
  atual="$(printf '%s' "$atual" | md5sum | cut -d' ' -f1)"
  date '+%Y-%m-%d %H:%M:%S' > "$stamp"
  printf '%s' "$atual" > "$hash"
  ok "$nome concluído"
}

banner() {
  cat <<'EOF'

███╗   ███╗ ██████╗  ██████╗ ████████╗██╗ ██████╗ ███╗   ██╗███████╗
████╗ ████║██╔═══██╗██╔═══██╗╚══██╔══╝██║██╔═══██╗████╗  ██║██╔════╝
██╔████╔██║██║   ██║██║   ██║   ██║   ██║██║   ██║██╔██╗ ██║█████╗
██║╚██╔╝██║██║   ██║██║   ██║   ██║   ██║██║   ██║██║╚██╗██║██╔══╝
██║ ╚═╝ ██║╚██████╔╝╚██████╔╝   ██║   ██║╚██████╔╝██║ ╚████║███████╗
╚═╝     ╚═╝ ╚═════╝  ╚═════╝    ╚═╝   ╚═╝ ╚═════╝ ╚═╝  ╚═╝╚══════╝

  Kernel mínimo + BusyBox + iwd  ·  Geração de ISO bootável  ·  Something-Linux
EOF
  printf '\n'
}

# Redireciona toda a saída para o terminal e para o log (depois de definir W/LOG)
exec > >(tee -a "$LOG") 2>&1

banner

# -----------------------------------------------------------------------------
# Pré-requisitos: root
# -----------------------------------------------------------------------------
[ "$EUID" = 0 ] || die "Rode este script como root (sudo ./something-linux.sh)"

# -----------------------------------------------------------------------------
# Detecta se já estamos dentro de um container Docker.
# Usa apenas /.dockerenv (mais confiável que /proc/1/cgroup, que pode dar
# falso positivo em sistemas como Arch/CachyOS).
# -----------------------------------------------------------------------------
in_container() {
  [ -f /.dockerenv ] && return 0
  return 1
}

# -----------------------------------------------------------------------------
# Detecta se estamos em um ambiente capaz de rodar a build (Ubuntu/Debian-like).
# Aceita /etc/os-release com ID=ubuntu/debian OU a presença do apt-get.
# -----------------------------------------------------------------------------
is_ubuntu_like() {
  grep -qE '^ID=(ubuntu|debian)' /etc/os-release 2>/dev/null && return 0
  command -v apt-get >/dev/null 2>&1 && return 0
  return 1
}

# -----------------------------------------------------------------------------
# Detecta se já estamos no Ubuntu; caso contrário, relança dentro de um
# container Ubuntu 24.04 (o build foi projetado para esse usuário).
# Nunca entra em container se já estiver dentro de um (evita loop infinito).
# -----------------------------------------------------------------------------
detect_pm() {
  if command -v apt-get   >/dev/null 2>&1; then echo apt;   return 0; fi
  if command -v pacman    >/dev/null 2>&1; then echo pacman; return 0; fi
  if command -v dnf       >/dev/null 2>&1; then echo dnf;    return 0; fi
  if command -v yum       >/dev/null 2>&1; then echo yum;    return 0; fi
  echo unknown; return 0
}

if ! is_ubuntu_like; then
  if in_container; then
    die "Não é Ubuntu/Debian e já estamos dentro de um container. Não é possível prosseguir sem Docker-in-Docker."
  fi
  step "Ambiente não é Ubuntu — preparando container Ubuntu 24.04"
  PM="$(detect_pm)"
  case "$PM" in
    apt)   apt-get update && apt-get install -y docker.io ;;
    pacman) pacman -Sy --needed --noconfirm docker ;;
    dnf)   dnf install -y docker ;;
    yum)   yum install -y docker ;;
    *)     die "Gerenciador de pacotes '$PM' não suportado. Instale o Docker manualmente e rode novamente." ;;
  esac
  systemctl start docker 2>/dev/null || service docker start 2>/dev/null || true
  info "Relançando o script dentro do container Ubuntu..."
  FORCE_ARGS=()
  [ "$FORCE" = 1 ] && FORCE_ARGS=(--force)
  exec docker run --rm -it -v "$ROOT_DIR":/work -w /work ubuntu:24.04 bash "./$(basename "$0")" "${FORCE_ARGS[@]}" "${@:2}"
fi

# -----------------------------------------------------------------------------
# Instala dependências de build (no Ubuntu / dentro do container)
# -----------------------------------------------------------------------------
step "Instalando dependências de build"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y build-essential bc bison flex libelf-dev libssl-dev pahole \
  git curl bzip2 cpio kmod python3 rsync ca-certificates squashfs-tools xorriso \
  mtools grub-pc-bin grub-efi-amd64-bin grub-common iputils-ping iwd \
  dbus wireless-regdb openssl util-linux sudo

# -----------------------------------------------------------------------------
# Estrutura de diretórios do rootfs
# (não apaga o que já foi compilado; só limpa tudo com --force)
# -----------------------------------------------------------------------------
step "Criando estrutura do rootfs"
if [ "$FORCE" = 1 ]; then
  rm -rf "$S" "$I" "$IR"
fi
mkdir -p "$S"/{proc,sys,dev,run,tmp,root,etc,var/log,var/lib/iwd} \
         "$S"/usr/{bin,sbin,lib,lib64,libexec/iwd} \
         "$I"/{boot/grub,live}
for d in bin sbin lib lib64; do ln -sfn usr/"$d" "$S/$d"; done

# -----------------------------------------------------------------------------
# 1. KERNEL
# -----------------------------------------------------------------------------
step "Kernel: fonte"
if [ ! -d "$W/linux" ]; then
  info "Clonando kernel Linux (torvalds/linux) — pode demorar..."
  git clone --depth 1 https://github.com/torvalds/linux "$W/linux"
else
  info "Fonte do kernel já presente, mantendo."
fi
cd "$W/linux"

step "Kernel: configuração"
HABILITAR=(BLK_DEV_INITRD DEVTMPFS DEVTMPFS_MOUNT TMPFS EFI EFI_STUB PCI USB USB_XHCI_HCD \
  USB_EHCI_HCD USB_STORAGE USB_UAS SCSI BLK_DEV_SD BLK_DEV_SR ATA SATA_AHCI ATA_PIIX \
  NVME_CORE BLK_DEV_NVME VMD ISO9660_FS JOLIET SQUASHFS SQUASHFS_ZSTD OVERLAY_FS \
  BLK_DEV_LOOP EXT4_FS VFAT_FS PACKET UNIX INET SYSFB_SIMPLEFB DRM DRM_SIMPLEDRM \
  FB FB_EFI FRAMEBUFFER_CONSOLE HID_GENERIC USB_HID MODULES MODULE_UNLOAD NETDEVICES \
  ETHERNET WLAN WIRELESS RFKILL NET_VENDOR_INTEL NET_VENDOR_REALTEK \
  NET_VENDOR_ATHEROS NET_VENDOR_BROADCOM WLAN_VENDOR_INTEL WLAN_VENDOR_ATH \
  WLAN_VENDOR_REALTEK WLAN_VENDOR_BROADCOM WLAN_VENDOR_MEDIATEK \
  CRYPTO_USER_API_HASH CRYPTO_USER_API_SKCIPHER KEY_DH_OPERATIONS)
MODULAR=(CFG80211 MAC80211 IWLWIFI IWLDVM IWLMVM ATH9K ATH9K_HTC ATH10K ATH10K_PCI \
  ATH11K ATH11K_PCI ATH12K RTW88 RTW88_8822BE RTW88_8822CE RTW88_8723DE RTW88_8821CE \
  RTW89 RTW89_8851BE RTW89_8852AE RTW89_8852BE RTW89_8852CE RTL8XXXU BRCMFMAC \
  MT7921E MT7921U MT7925E MT76x2U E1000 E1000E IGB IGC R8169 ATL1C ALX TIGON3 I2C_HID_ACPI)

if [ "$FORCE" = 1 ] || ! etapa_concluida kernel-config "$W/linux/.config"; then
  make x86_64_defconfig
  for o in "${HABILITAR[@]}"; do ./scripts/config --enable "$o"; done
  for o in "${MODULAR[@]}"; do ./scripts/config --module "$o"; done
  ./scripts/config --enable BRCMFMAC_PCIE --enable BRCMFMAC_USB
  make olddefconfig
  marcar_concluida kernel-config "$W/linux/.config"
else
  info "Configuração do kernel já aplicada (pulando)."
fi

step "Kernel: compilação e módulos"
if [ "$FORCE" = 1 ] || ! etapa_concluida kernel-build "$I/boot/vmlinuz" "$W/linux/.config"; then
  make -j"$(nproc)"
  mkdir -p "$I/boot"
  make INSTALL_MOD_PATH="$S" modules_install
  cp arch/x86/boot/bzImage "$I/boot/vmlinuz"
  marcar_concluida kernel-build "$I/boot/vmlinuz" "$W/linux/.config"
else
  info "Kernel já compilado (pulando)."
fi

# -----------------------------------------------------------------------------
# 2. FIRMWARE
# -----------------------------------------------------------------------------
step "Firmware (linux-firmware)"
if [ ! -d "$W/firmware" ]; then
  git clone --depth 1 https://gitlab.com/kernel-firmware/linux-firmware.git "$W/firmware"
fi
# Garante que o diretório de destino existe
mkdir -p "$S/usr/lib/firmware"
if [ "$FORCE" = 1 ] || ! etapa_concluida firmware-install "$S/usr/lib/firmware" "$W/firmware/Makefile"; then
  # O make install do linux-firmware usa copy-firmware.sh, que falha com
  # symlinks quebrados/loops (nvidia/*/gsp/gsp). Copiamos manualmente,
  # ignorando symlinks quebrados, para evitar o erro.
  info "Copiando firmware manualmente (ignorando symlinks quebrados)..."
  # Copia tudo de uma vez (muito mais rápido que find -exec cp arquivo por arquivo).
  # Symlinks quebrados são copiados como links pendentes (não apontam para nada
  # dentro do rootfs, o que é aceitável para firmware).
  cp -r "$W/firmware/." "$S/usr/lib/firmware/" 2>/dev/null || true
  cp -L /lib/firmware/regulatory.db* "$S/usr/lib/firmware/" 2>/dev/null || true
  cp -L /usr/lib/firmware/regulatory.db* "$S/usr/lib/firmware/" 2>/dev/null || true
  marcar_concluida firmware-install "$W/firmware/Makefile"
else
  info "Firmware já instalado (pulando)."
fi

# -----------------------------------------------------------------------------
# 3. BUSYBOX (compilado do fonte oficial, sem marcas de Ubuntu, com su)
# -----------------------------------------------------------------------------
step "BusyBox (fonte oficial, banner Something-Linux)"
BB_VER="1.37.0"
BB_DIR="$W/busybox-$BB_VER"
if [ ! -f "$BB_DIR/busybox" ]; then
  if [ ! -d "$BB_DIR" ]; then
    info "Baixando BusyBox $BB_VER..."
    curl -fsSL "https://busybox.net/downloads/busybox-$BB_VER.tar.bz2" -o "$W/busybox.tar.bz2"
    tar -xjf "$W/busybox.tar.bz2" -C "$W"
  fi
  cd "$BB_DIR"
  make defconfig </dev/null >"$W/busybox-build.log" 2>&1
  # Estático + su/adduser/addgroup (tc desativado: incompatível com headers 6.8)
  sed -i \
    -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
    -e 's/^# CONFIG_SU is not set/CONFIG_SU=y/' \
    -e 's/^# CONFIG_ADDUSER is not set/CONFIG_ADDUSER=y/' \
    -e 's/^# CONFIG_ADDGROUP is not set/CONFIG_ADDGROUP=y/' \
    -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' \
    .config
  # Banner próprio (sem "(Ubuntu ...)" do pacote busybox-static)
  sed -i 's|^const char bb_banner\[\] ALIGN1 = .*|const char bb_banner[] ALIGN1 = "BusyBox v" BB_VER " (Something-Linux)";|' libbb/messages.c
  make -j"$(nproc)" >>"$W/busybox-build.log" 2>&1 || { tail -40 "$W/busybox-build.log"; die "Falha ao compilar BusyBox"; }
  ok "BusyBox $BB_VER compilado (banner Something-Linux)"
fi
if [ "$FORCE" = 1 ] || ! etapa_concluida busybox-install "$S/usr/bin/busybox"; then
  cp "$BB_DIR/busybox" "$S/usr/bin/busybox"
  # Remove referência residual do glibc Ubuntu (linkagem estática) — mesmo tamanho
  python3 -c '
import sys
p = sys.argv[1]
b = open(p, "rb").read()
b = b.replace(b"bugs.launchpad.net/ubuntu/", b"bugs.launchpad.net/kernel/")
open(p, "wb").write(b)
' "$S/usr/bin/busybox"
  for a in $("$S/usr/bin/busybox" --list); do
    [ "$a" = busybox ] || ln -sfn busybox "$S/usr/bin/$a"
  done
  marcar_concluida busybox-install "$S/usr/bin/busybox"
else
  info "BusyBox já instalado (pulando)."
fi

# -----------------------------------------------------------------------------
# 4. FERRAMENTAS EXTRAS
# -----------------------------------------------------------------------------
step "Ferramentas extras (ping, kmod, dbus-daemon, iwctl, iwd, sudo)"
for p in ping kmod dbus-daemon iwctl sudo; do
  src="$(command -v "$p" 2>/dev/null)" || { warn "$p não encontrado no host, pulando"; continue; }
  cp -L --remove-destination "$src" "$S/usr/bin/"
done
# Plugins do sudo (sudoers.so, libsudo_util.so.0, etc.)
if [ -d /usr/libexec/sudo ]; then
  mkdir -p "$S/usr/libexec/sudo"
  cp -Lr /usr/libexec/sudo/. "$S/usr/libexec/sudo/"
  # libsudo_util.so.0 fica em /usr/libexec/sudo (fora do ldconfig -p do host);
  # disponibilize-a também em /usr/lib para o dynamic linker encontrá-la.
  cp -L /usr/libexec/sudo/libsudo_util.so.* "$S/usr/lib/" 2>/dev/null || true
fi
# Módulos PAM (libpam.so.0 é NEEDED de sudoers.so; sem pam_unix.so e
# /etc/pam.d/sudo o pam_start() aborta com "Critical error - immediate abort")
mkdir -p "$S/usr/lib/security" "$S/usr/lib/x86_64-linux-gnu/security"
for m in pam_unix.so pam_deny.so pam_permit.so; do
  if [ -f "/usr/lib/x86_64-linux-gnu/security/$m" ]; then
    cp -L "/usr/lib/x86_64-linux-gnu/security/$m" "$S/usr/lib/security/"
    cp -L "/usr/lib/x86_64-linux-gnu/security/$m" "$S/usr/lib/x86_64-linux-gnu/security/"
  fi
done
# No Ubuntu 24.04 o daemon iwd é /usr/libexec/iwd (arquivo, não diretório)
iwd_src="$(command -v iwd 2>/dev/null)" || true
if [ -z "$iwd_src" ] && [ -f /usr/libexec/iwd ]; then iwd_src=/usr/libexec/iwd; fi
if [ -n "$iwd_src" ] && [ -f "$iwd_src" ]; then
  cp -L --remove-destination "$iwd_src" "$S/usr/libexec/iwd/iwd"
else
  warn "iwd não encontrado no host, pulando"
fi
# sudo e sesh precisam de setuid root para elevar privilégios
chmod 4755 "$S/usr/bin/sudo" 2>/dev/null || true
chmod 4755 "$S/usr/libexec/sudo/sesh" 2>/dev/null || true
for p in modprobe insmod lsmod; do ln -sfn kmod "$S/usr/bin/$p"; done

# -----------------------------------------------------------------------------
# 5. GERENCIADORES DE PACOTES (apt/dpkg, dnf; pacman/yay/paru compilados opcionalmente depois)
# -----------------------------------------------------------------------------
step "Instalando gerenciadores de pacotes"
if [ "$FORCE" = 1 ] || ! etapa_concluida managers-install; then
  # apt/dpkg já vem no rootfs Ubuntu 24.04
  apt-get install -y -qq meson >/dev/null 2>&1 || true
  if command -v apt-get >/dev/null 2>&1; then
    info "apt/dpkg já disponíveis (rootfs Ubuntu 24.04)."
  fi
  # dnf via Python3.12 (script /usr/bin/dnf-3)
  if ! command -v dnf-3 >/dev/null 2>&1; then
    apt-get update -qq && apt-get install -y -qq dnf >/dev/null 2>&1 || true
  fi
  # stage COAST 0.1 wrapper (já compilado no host; aqui apenas garante presença e wrapper)
  mkdir -p "$W/coast-src"
  if [ ! -d "$W/coast-src/.git" ]; then
    git clone --depth 1 https://github.com/nicholasmayer/coast.git "$W/coast-src" 2>/dev/null || true
  fi
  if [ -d "$W/coast-src" ]; then
    cd "$W/coast-src"
    make clean >/dev/null 2>&1
    make >/dev/null 2>&1
    if [ $? -eq 0 ] && [ -x bin/coast ]; then
      mkdir -p "$S/usr/bin"
      cp -a bin/coast "$S/usr/bin/coast"
      chmod +x "$S/usr/bin/coast"
      # Garantir wrapper com COAST_ROOT
      printf 'COAST_ROOT="/etc/coast"\n' > "$S/etc/coast.conf"
    fi
  fi
  marcar_concluida managers-install
fi

# -----------------------------------------------------------------------------
# 6. COAST - Universal Package Manager for Something Linux
# -----------------------------------------------------------------------------
step "Instalando COAST 0.1"
if [ "$FORCE" = 1 ] || ! etapa_concluida coast-install; then
  mkdir -p "$W/coast-src"
  if [ ! -d "$W/coast-src/.git" ]; then
    git clone --depth 1 https://github.com/Something-Linux/coast.git "$W/coast-src"
  fi
  cd "$W/coast-src"
  make clean >/dev/null 2>&1
  make >/dev/null 2>&1
  if [ $? -ne 0 ]; then
    die "Falha ao compilar COAST"
  fi
  mkdir -p /usr/libexec
  cp -f bin/coast /usr/libexec/coast
  chmod 755 /usr/libexec/coast
  # Wrapper com COAST_ROOT padrão
  mkdir -p /usr/bin
  printf '#!/bin/sh\nCOAST_ROOT=/etc/coast\nexport COAST_ROOT\nexec /usr/libexec/coast/coast "$$@"\n' > /usr/bin/coast
  chmod 755 /usr/bin/coast
  # Configuração inicial mínima
  mkdir -p /etc/coast
  printf 'mode=ask\ncolor=true\nshow_all_managers=true\nconfirm_install=true\nconfirm_remove=true\n' > /etc/coast/coast.conf
  marcar_concluida coast-install
else
  info "COAST já instalado (pulando)."
fi

# -----------------------------------------------------------------------------
# 7. RESOLUÇÃO DE BIBLIOTECAS COMPARTILHADAS
# -----------------------------------------------------------------------------
step "Resolvendo bibliotecas compartilhadas"
again=1
while [ "$again" = 1 ]; do
  again=0
  for f in "$S/usr/bin/ping" "$S/usr/bin/kmod" "$S/usr/bin/dbus-daemon" \
           "$S/usr/bin/iwctl" "$S/usr/bin/sudo" "$S/usr/libexec/iwd/iwd" \
           "$S/usr/libexec/sudo/"*.so* "$S/usr/lib/security/"*.so* \
           "$S/usr/lib/x86_64-linux-gnu/security/"*.so* "$S"/usr/lib/*.so*; do
    [ -f "$f" ] || continue
    for n in $(objdump -p "$f" 2>/dev/null | awk '/NEEDED/{print $2}'); do
      if [ -e "$S/usr/lib/$n" ] || [ -e "$S/usr/lib64/$n" ]; then
        continue
      fi
      src="$(ldconfig -p | awk -v n="$n" '$1==n && /x86-64/{print $NF; exit}')"
      if [ -z "$src" ]; then
        die "Biblioteca $n não encontrada para $f"
      fi
      cp -L "$src" "$S/usr/lib/$n"
      again=1
    done
  done
done
ok "Bibliotecas resolvidas"

# -----------------------------------------------------------------------------
# 6. TOOLCHAIN (gcc, g++, make, binutils, libc6-dev)
# -----------------------------------------------------------------------------
step "Toolchain (gcc, g++, make, binutils, libc6-dev)"
if [ "$FORCE" = 1 ] || ! etapa_concluida toolchain-install "$S/usr/bin/gcc"; then
  mapfile -t pkgs < <(apt-cache depends --recurse --no-recommends --no-suggests \
    --no-conflicts --no-breaks --no-replaces --no-enhances gcc g++ make binutils libc6-dev \
    | grep '^\w' | sort -u)
  : > "$W/devfiles"
  for p in "${pkgs[@]}"; do
    dpkg -L "$p" 2>/dev/null | while read -r f; do
      case "$f" in /usr/share/doc/*|/usr/share/man/*) continue ;; esac
      if [ -L "$f" ] || [ -f "$f" ]; then echo ".$f"; fi
    done
  done | sort -u > "$W/devfiles"
  tar -C / -cf - -T "$W/devfiles" | tar -C "$S" --keep-directory-symlink -xf -
  ln -sfn gcc "$S/usr/bin/cc"
  ln -sfn g++ "$S/usr/bin/c++"
  marcar_concluida toolchain-install "$S/usr/bin/gcc"
else
  info "Toolchain já copiado (pulando)."
fi

# -----------------------------------------------------------------------------
# 7. CONFIGURAÇÕES DO SISTEMA GERADO
# -----------------------------------------------------------------------------
step "Configurando sistema gerado"
mkdir -p "$S/etc/iwd" "$S/etc/dbus-1" "$S/etc/ssl/certs" \
         "$S/etc/sudoers.d" "$S/etc/pam.d" "$S/home/user"
cp /etc/ssl/certs/ca-certificates.crt "$S/etc/ssl/certs/"
printf '/usr/lib/x86_64-linux-gnu\n/usr/lib\n/usr/libexec/sudo\n' > "$S/etc/ld.so.conf"
ldconfig -r "$S"

# O ldconfig do host grava sua versão (com "Ubuntu GLIBC ...") no cabeçalho
# do ld.so.cache. Substitui essa assinatura sem alterar o tamanho/offsets.
python3 - "$S/etc/ld.so.cache" <<'PY'
import sys
p = sys.argv[1]
with open(p, "rb") as f:
    d = bytearray(f.read())
i = d.find(b"ldconfig (Ubuntu ")
if i >= 0:
    j = d.find(b") stable release version", i)
    if j >= 0:
        j += 1
        new = b"ldconfig (Something-Linux)"
        if len(new) <= j - i:
            d[i:j] = new + b"\0" * (j - i - len(new))
            with open(p, "wb") as f:
                f.write(d)
PY

# Identidade própria (sem marcas de Ubuntu/Debian no sistema gerado)
rm -rf "$S/etc/lsb-release" "$S/etc/debian_version" "$S/etc/apt" "$S/etc/dpkg"
cat > "$S/etc/os-release" <<'EOF'
NAME="Something-Linux"
ID=something-linux
ID_LIKE=linux
PRETTY_NAME="Something-Linux"
VERSION="1.0"
VERSION_ID="1.0"
EOF
printf 'Something-Linux  (login: root ou user)\n\n' > "$S/etc/issue"
cp "$S/etc/issue" "$S/etc/issue.net"
echo 'something-linux' > "$S/etc/hostname"
printf '127.0.0.1\tlocalhost localhost.localdomain something-linux\n::1\tlocalhost ip6-localhost ip6-loopback\n' > "$S/etc/hosts"

# Usuário comum + sudo
USER_NAME="${USER_NAME:-user}"
USER_PASS="${USER_PASS:-something}"
PASS_HASH="$(openssl passwd -6 -salt "$(openssl rand -hex 8)" "$USER_PASS")"
echo 'root:x:0:0:root:/root:/bin/sh' > "$S/etc/passwd"
echo "$USER_NAME:x:1000:1000:$USER_NAME:/home/$USER_NAME:/bin/sh" >> "$S/etc/passwd"
echo 'root:x:0:' > "$S/etc/group"
echo "sudo:x:27:$USER_NAME" >> "$S/etc/group"
echo "$USER_NAME:x:1000:" >> "$S/etc/group"
echo 'root:!:19800:0:99999:7:::' > "$S/etc/shadow"
echo "$USER_NAME:$PASS_HASH:19800:0:99999:7:::" >> "$S/etc/shadow"
chmod 0600 "$S/etc/shadow"
chown 1000:1000 "$S/home/$USER_NAME"
cat > "$S/etc/nsswitch.conf" <<'EOF'
passwd: files
group:  files
shadow: files
EOF
cat > "$S/etc/sudoers" <<'EOF'
Defaults env_reset
Defaults secure_path="/usr/bin:/usr/sbin:/bin:/sbin"
root    ALL=(ALL:ALL) ALL
%sudo   ALL=(ALL:ALL) ALL
EOF
chmod 0440 "$S/etc/sudoers"
chmod 0750 "$S/etc/sudoers.d"
# PAM mínimo e autocontido para o sudo (sem includes do Ubuntu)
for svc in sudo sudo-i other; do
  cat > "$S/etc/pam.d/$svc" <<'EOF'
#%PAM-1.0
auth       sufficient   pam_unix.so nullok
auth       required     pam_deny.so
account    required     pam_unix.so
session    required     pam_unix.so
EOF
done
info "Usuário '$USER_NAME' criado (senha padrão: $USER_PASS) — use sudo para elevar privilégios"

# testa o compilador dentro do sistema gerado
info "Testando compilador dentro do chroot..."
printf '#include <stdio.h>\nint main(){puts("gcc ok");}\n' > "$S/tmp/t.c"
chroot "$S" /bin/sh -c 'PATH=/usr/bin gcc /tmp/t.c -o /tmp/t && /tmp/t'
rm -f "$S/tmp/t" "$S/tmp/t.c"

echo 'nameserver 1.1.1.1' > "$S/etc/resolv.conf"
openssl rand -hex 16 > "$S/etc/machine-id"
printf '[General]\nEnableNetworkConfiguration=true\n\n[Network]\nNameResolvingService=none\n' > "$S/etc/iwd/main.conf"
cat > "$S/etc/dbus-1/system.conf" <<'DBUS'
<busconfig>
  <type>system</type>
  <listen>unix:path=/run/dbus/system_bus_socket</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow send_destination="*" eavesdrop="true"/>
    <allow receive_sender="*"/>
    <allow own="*"/>
  </policy>
</busconfig>
DBUS
cat > "$S/etc/udhcpc.sh" <<'DHCP'
#!/bin/sh
case $1 in
  deconfig) ip addr flush dev $interface ;;
  bound|renew)
    ip addr flush dev $interface
    ip addr add $ip/$mask dev $interface
    for r in $router; do ip route replace default via $r dev $interface; break; done ;;
esac
DHCP
cat > "$S/usr/bin/wifi" <<'WIFI'
#!/bin/sh
i=$(ls /sys/class/net | grep -m1 '^wl') || { echo "Nenhuma placa Wi-Fi detectada"; exit 1; }
iwctl station $i scan
sleep 3
iwctl station $i get-networks
printf 'Nome da rede: '; read -r ssid
iwctl station $i connect "$ssid"
WIFI
cat > "$S/usr/sbin/init" <<'INIT'
#!/bin/sh
export PATH=/usr/bin:/usr/sbin HOME=/root
mount -t proc none /proc
mount -t sysfs none /sys
mount -t tmpfs none /run
mkdir -p /run/dbus
for n in 1 2; do
  find /sys/devices -name modalias -exec cat {} + | sort -u | xargs modprobe -a -b -q 2>/dev/null
  sleep 3
done
ip link set lo up
for p in /sys/class/net/e*; do
  [ -e "$p" ] || continue
  ip link set "${p##*/}" up
  udhcpc -i "${p##*/}" -s /etc/udhcpc.sh -b
done
dbus-daemon --config-file=/etc/dbus-1/system.conf --fork --nopidfile
/usr/libexec/iwd/iwd >/var/log/iwd.log 2>&1 &
echo "Something-Linux. Para Wi-Fi, digite: wifi"
cd /root
while :; do getty -n -l /bin/sh 38400 tty1; done
INIT
chmod +x "$S/usr/sbin/init" "$S/usr/bin/wifi" "$S/etc/udhcpc.sh"

# -----------------------------------------------------------------------------
# 8. INITRAMFS
# -----------------------------------------------------------------------------
step "Criando initramfs"
if [ "$FORCE" = 1 ] || ! etapa_concluida initramfs-build "$I/boot/initrd.gz" "$0"; then
  mkdir -p "$IR"/{bin,proc,sys,dev,cd,ro,rw,new}
  cp "$S/usr/bin/busybox" "$IR/bin/"
  cat > "$IR/init" <<'RD'
#!/bin/busybox sh
B=/bin/busybox
$B mount -t proc none /proc
$B mount -t sysfs none /sys
$B mount -t devtmpfs none /dev
for t in $($B seq 30); do
  for d in /sys/class/block/*; do
    $B mount -t iso9660 -o ro /dev/${d##*/} /cd 2>/dev/null || continue
    [ -f /cd/live/rootfs.squashfs ] && break 2
    $B umount /cd
  done
  $B sleep 1
done
$B mount -t squashfs -o loop,ro /cd/live/rootfs.squashfs /ro || exec $B sh
$B mount -t tmpfs none /rw
$B mkdir /rw/up /rw/work
$B mount -t overlay overlay -o lowerdir=/ro,upperdir=/rw/up,workdir=/rw/work /new
$B mount --move /dev /new/dev
exec $B switch_root /new /usr/sbin/init
RD
  chmod +x "$IR/init"
  (cd "$IR" && find . | cpio -o -H newc | gzip) > "$I/boot/initrd.gz"
  marcar_concluida initramfs-build "$I/boot/initrd.gz" "$0"
else
  info "Initramfs já criado (pulando)."
fi

# -----------------------------------------------------------------------------
# 9. SQUASHFS + ISO
# -----------------------------------------------------------------------------
step "Criando rootfs squashfs e ISO"
mksquashfs "$S" "$I/live/rootfs.squashfs" -comp zstd -noappend
if [ "$FORCE" = 1 ] || ! etapa_concluida iso-build "$W/something-linux.iso" "$I/boot/vmlinuz" "$I/boot/initrd.gz" "$I/live/rootfs.squashfs"; then
  printf 'set timeout=5\nmenuentry "Something-Linux" {\n  linux /boot/vmlinuz\n  initrd /boot/initrd.gz\n}\n' > "$I/boot/grub/grub.cfg"
  grub-mkrescue -o "$W/something-linux.iso" "$I" -- -volid SOMETHING
  marcar_concluida iso-build "$W/something-linux.iso" "$I/boot/vmlinuz" "$I/boot/initrd.gz" "$I/live/rootfs.squashfs"
else
  info "ISO já gerada (pulando grub-mkrescue)."
fi
ok "ISO gerada: $W/something-linux.iso"

# -----------------------------------------------------------------------------
# Resumo final
# -----------------------------------------------------------------------------
printf '\n%b================ RESUMO DA BUILD ================%b\n' "$BOLD$GREEN" "$RESET"
ok "Kernel:      $I/boot/vmlinuz"
ok "Initramfs:   $I/boot/initrd.gz"
ok "SquashFS:    $I/live/rootfs.squashfs"
ok "ISO:         $W/something-linux.iso"
ok "Login:       root  ou  $USER_NAME (senha: $USER_PASS) + sudo"
ok "Log:         $LOG"
printf '\n%bBuild concluída com sucesso!%b\n' "$BOLD$GREEN" "$RESET"
