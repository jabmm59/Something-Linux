#!/bin/bash
# check-errors.sh - Encontra o motivo de um erro durante o processo da build.
# Uso: ./check-errors.sh [caminho_do_build] [linhas_de_contexto]
set -uo pipefail

ROOT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
W="${1:-$ROOT_DIR/build}"
CTX="${2:-3}"
LOG="$W/build.log"
STATE="$W/.build-state"

# Cores (apenas em terminal)
if [ -t 1 ]; then
  BOLD='\033[1m'; DIM='\033[2m'
  RED='\033[31m'; GREEN='\033[32m'; YELLOW='\033[33m'
  BLUE='\033[34m'; CYAN='\033[36m'; RESET='\033[0m'
else
  BOLD=''; DIM=''; RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; RESET=''
fi

strip_ansi() {
  sed 's/\x1b\[[0-9;]*m//g; s/\x1b\[[0-9;]*[A-Za-z]//g'
}

titulo() { printf '\n%b%s%b\n' "$BOLD$CYAN" "${*}" "$RESET"; }
destaque() { printf '  %b%s%b\n' "$YELLOW" "${*}" "$RESET"; }

if [ ! -f "$LOG" ]; then
  printf '%b[NENHUM LOG]%b Não foi encontrado %s. Rode ./something-linux.sh primeiro.\n' "$RED" "$RESET" "$LOG"
  exit 0
fi

printf '%b=== DIAGNÓSTICO DE ERROS — %s ===%b\n' "$BOLD" "$W" "$RESET"

# -----------------------------------------------------------------------------
# 1. Estado das etapas
# -----------------------------------------------------------------------------
titulo "Etapas da build"
if [ -d "$STATE" ]; then
  for etapa in kernel-config kernel-build firmware-install busybox-install toolchain-install initramfs-build iso-build; do
    stamp="$STATE/$etapa.stamp"
    if [ -f "$stamp" ]; then
      printf '  %b[OK]%b   %-22s concluído em %s\n' "$GREEN" "$RESET" "$etapa" "$(cat "$stamp")"
    else
      printf '  %b[FALTA]%b %-22s não concluído\n' "$RED" "$RESET" "$etapa"
    fi
  done
else
  printf '  %b[N/A]%b diretório de estado não encontrado.\n' "$RED" "$RESET"
fi

# -----------------------------------------------------------------------------
# 2. Linhas de erro no log
# -----------------------------------------------------------------------------
titulo "Linhas de erro encontradas no log ($LOG)"
# Remove códigos de cor e busca padrões de erro/falha com um pouco de contexto.
erros="$(strip_ansi < "$LOG" \
  | grep -inE \
      -e 'error' -e 'failed' -e 'failure' \
      -e 'não encontrado' -e 'not found' -e 'no such file' -e 'permission denied' \
      -e 'command not found' -e 'cannot' -e 'could not' -e 'unable to' \
      -e 'exit [1-9][0-9]*' -e 'error:' -e 'failed:' \
  | grep -vE \
      -e 'liberror-perl' -e 'error-perl' \
      -e 'Selecting previously unselected package' \
      -e 'Unpacking liberror-perl' \
      -e 'Setting up liberror-perl' \
  | head -80)" || true

if [ -z "$erros" ]; then
  printf '  %bNenhuma linha de erro óbvia encontrada no log.%b\n' "$GREEN" "$RESET"
else
  printf '%s\n' "$erros" | while IFS= read -r linha; do
    # tenta extrair número de linha do grep -n
    num="$(printf '%s' "$linha" | cut -d: -f1)"
    conteudo="$(printf '%s' "$linha" | cut -d: -f2-)"
    if [ -n "$num" ] && [ "$num" -eq "$num" ] 2>/dev/null; then
      ini=$((num - CTX)); [ "$ini" -lt 1 ] && ini=1
      fim=$((num + CTX))
      destaque "--- em torno da linha $num ---"
      strip_ansi < "$LOG" | sed -n "${ini},${fim}p" | while IFS= read -r ctxlinha; do
        if [ "$(printf '%s' "$ctxlinha" | cut -c1-$((${#num}+1)))" = "$num:" ]; then
          printf '  %b>%s%b %s\n' "$RED" "$BOLD" "$RESET" "$ctxlinha"
        else
          printf '     %s\n' "$ctxlinha"
        fi
      done
    else
      printf '  %s\n' "$conteudo"
    fi
  done
fi

# -----------------------------------------------------------------------------
# 3. Últimas linhas do log (caso a build tenha morrido sem "error" explícito)
# -----------------------------------------------------------------------------
titulo "Últimas 20 linhas do log"
strip_ansi < "$LOG" | tail -n 20 | while IFS= read -r l; do printf '  %s\n' "$l"; done

# -----------------------------------------------------------------------------
# 4. Dicas de solução por categoria
# -----------------------------------------------------------------------------
titulo "Possíveis causas e soluções"
plano() { printf '  %b▸%b %s\n' "$GREEN" "$RESET" "${*};"; }

conteudo_sem_cor="$(strip_ansi < "$LOG")"

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'docker|não foi possível instalar docker|Gerenciador'; then
  plano "O host não é Ubuntu e o Docker não pôde ser instalado/iniciado."
  plano "  Solução: instale o Docker manualmente (apt install docker.io) e rode com sudo."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'E: |Unable to locate package|could not download|404|Temporary failure'; then
  plano "Falha ao instalar pacotes apt (rede indisponível ou pacote inexistente)."
  plano "  Solução: verifique a conexão com a internet e rode 'apt-get update' manualmente."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'git clone|repository|not found.*github|gitlab'; then
  plano "Falha ao clonar kernel ou linux-firmware."
  plano "  Solução: verifique a rede e se o git está instalado; as pastas build/linux e build/firmware podem estar corrompidas — remova-as e rode novamente."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'make.*error|Error [0-9]|error:'; then
  plano "Falha na compilação do kernel ou módulos."
  plano "  Solução: inspecione as linhas de erro acima; causas comuns são .config incompatível ou falta de pacotes (bc, bison, flex, libelf-dev, libssl-dev, pahole)."
  plano "  Use './something-linux.sh --force' para limpar o cache e reconstruir do zero."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'Biblioteca.*não encontrada|ldconfig|NEEDED'; then
  plano "Biblioteca compartilhada ausente no rootfs."
  plano "  Solução: o script resolve dependências automaticamente; se persistir, instale 'libc-bin' no host e verifique se objdump está disponível."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'grub-mkrescue|xorriso|ISO.*falhou|Erro.*ISO'; then
  plano "Falha ao gerar a ISO (grub-mkrescue/xorriso)."
  plano "  Solução: instale grub-pc-bin, grub-efi-amd64-bin, grub-common, xorriso, mtools e squashfs-tools."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'chroot|gcc ok|compilador'; then
  plano "Falha ao testar o compilador dentro do chroot."
  plano "  Solução: garanta que o pacote 'util-linux' (fornece chroot) está instalado e que gcc/binutils foram copiados para o rootfs."
fi

if printf '%s' "$conteudo_sem_cor" | grep -qiE 'Permission denied|permissão'; then
  plano "Erro de permissão."
  plano "  Solução: rode o script como root (sudo ./something-linux.sh)."
fi

printf '\n%bDica:%b rode novamente com %b./something-linux.sh --force%b para reconstruir do zero ignorando o cache.\n' "$DIM" "$RESET" "$YELLOW" "$RESET"
printf '\n'
