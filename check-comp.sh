#!/bin/bash
# check-comp.sh - Reporta quais etapas/arquivos foram ou não compilados.
# Uso: ./check-comp.sh [caminho_do_build]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
W="${1:-$ROOT_DIR/build}"
STATE="$W/.build-state"
S="$W/root"
I="$W/iso"

# Cores (apenas em terminal)
if [ -t 1 ]; then
  BOLD='\033[1m'; DIM='\033[2m'
  GREEN='\033[32m'; RED='\033[31m'; YELLOW='\033[33m'
  CYAN='\033[36m'; RESET='\033[0m'
else
  BOLD=''; DIM=''; GREEN=''; RED=''; YELLOW=''; CYAN=''; RESET=''
fi

if [ ! -d "$STATE" ]; then
  printf '%b[NENHUM ESTADO]%b Rode ./something-linux.sh primeiro para gerar o build em %s\n' "$RED" "$RESET" "$W"
  exit 0
fi

printf '\n%bSTATUS DA BUILD — %s%b\n\n' "$BOLD$CYAN" "$W" "$RESET"
printf '%-28s %-12s %-42s %s\n' "ETAPA" "STATUS" "ARQUIVO / DIRETÓRIO" "DETALHES"
printf -- '-%-27s -%-11s -%-41s -%s\n' "" "" "" ""

# registrar <etapa> <saida> <descricao>
registrar() {
  local etapa="$1" saida="$2" desc="$3"
  local stamp="$STATE/$etapa.stamp" hash="$STATE/$etapa.hash"
  local status="PENDENTE" cor="$RED" detalhe="não iniciado"
  if [ -e "$saida" ]; then
    if [ -f "$stamp" ] && [ -f "$hash" ]; then
      status="CONCLUÍDO"; cor="$GREEN"
      detalhe="$(cat "$stamp" 2>/dev/null)"
    else
      status="DESATUALIZADO"; cor="$YELLOW"
      detalhe="arquivo existe, mas sem registro de build válido"
    fi
  elif [ -f "$stamp" ]; then
    status="INCOMPLETO"; cor="$YELLOW"
    detalhe="estampa existe, mas saída está ausente"
  fi
  printf '%-28s %b%-12s%b %-42s %s\n' "$etapa" "$cor" "$status" "$RESET" "$saida" "$detalhe"
}

registrar kernel-config     "$W/linux/.config"            "Configuração do kernel (.config)"
registrar kernel-build      "$I/boot/vmlinuz"             "Imagem do kernel (bzImage → vmlinuz)"
registrar firmware-install  "$S/usr/lib/firmware"         "Firmware (linux-firmware)"
registrar busybox-install   "$S/usr/bin/busybox"          "BusyBox + applets symlinkados"
registrar toolchain-install "$S/usr/bin/gcc"              "Toolchain (gcc/g++/make/binutils)"
registrar initramfs-build   "$I/boot/initrd.gz"           "Initramfs (initrd.gz)"
registrar iso-build         "$W/something-linux.iso"      "ISO bootável (grub-mkrescue)"

printf '\n'
total=0; concluidos=0; pendentes=0; desatualizados=0
for etapa in kernel-config kernel-build firmware-install busybox-install toolchain-install initramfs-build iso-build; do
  total=$((total + 1))
  stamp="$STATE/$etapa.stamp"
  saida=""
  case "$etapa" in
    kernel-config)     saida="$W/linux/.config" ;;
    kernel-build)      saida="$I/boot/vmlinuz" ;;
    firmware-install)  saida="$S/usr/lib/firmware" ;;
    busybox-install)   saida="$S/usr/bin/busybox" ;;
    toolchain-install) saida="$S/usr/bin/gcc" ;;
    initramfs-build)   saida="$I/boot/initrd.gz" ;;
    iso-build)         saida="$W/something-linux.iso" ;;
  esac
  if [ -f "$stamp" ] && [ -e "$saida" ]; then
    concluidos=$((concluidos + 1))
  elif [ -f "$stamp" ] || [ -e "$saida" ]; then
    desatualizados=$((desatualizados + 1))
  else
    pendentes=$((pendentes + 1))
  fi
done
printf 'Etapas: %d  |  %bConcluídas: %d%b  |  %bPendentes: %d%b  |  %bIncompletas: %d%b\n' \
  "$total" "$GREEN" "$concluidos" "$RESET" "$YELLOW" "$pendentes" "$RESET" "$YELLOW" "$desatualizados" "$RESET"

if [ "$concluidos" = "$total" ]; then
  printf '\n%bTodas as etapas foram concluídas.%b\n' "$GREEN" "$RESET"
elif [ "$concluidos" -gt 0 ]; then
  printf '\n%bA build está parcial. Rode ./something-linux.sh para continuar de onde parou.%b\n' "$YELLOW" "$RESET"
else
  printf '\n%bNenhuma etapa foi concluída ainda.%b\n' "$RED" "$RESET"
fi
printf '\n'
