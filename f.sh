#!/usr/bin/env bash
# Pós-instalação do Fedora: RPM Fusion, remoção de apps, driver NVIDIA + Secure Boot.
# Reutilizável: cada etapa verifica o estado atual e pula o que já foi feito.
# Uso: bash fedora-postinstall.sh
set -euo pipefail

REMOVE_PKGS=(libreoffice firefox thunderbird nheko)
NVIDIA_PKGS=(akmod-nvidia xorg-x11-drv-nvidia-cuda)
MOK_KEY=/etc/pki/akmods/certs/public_key.der
NEED_REBOOT=0

log()  { printf '\033[1;34m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
skip() { printf '\033[1;33m[=]\033[0m %s — já aplicado, pulando\n' "$*"; }
warn() { printf '\033[1;31m[!]\033[0m %s\n' "$*"; }

if [[ $EUID -ne 0 ]]; then
  exec sudo -E bash "$0" "$@"
fi

pkg_installed() { rpm -q --quiet "$1"; }

install_pkgs() {
  local missing=() p
  for p in "$@"; do
    pkg_installed "$p" || missing+=("$p")
  done
  if ((${#missing[@]})); then
    log "Instalando: ${missing[*]}"
    dnf install -y "${missing[@]}"
    ok "Instalado: ${missing[*]}"
  else
    skip "pacotes: $*"
  fi
}

# Remove todos os pacotes instalados cujo nome começa com um dos prefixos informados
remove_prefixes() {
  local regex found=()
  regex="^($(IFS='|'; echo "$*"))"
  mapfile -t found < <(rpm -qa --qf '%{NAME}\n' | grep -E "$regex" | sort -u || true)
  if ((${#found[@]})); then
    log "Removendo: ${found[*]}"
    dnf remove -y "${found[@]}"
    ok "Removido: ${found[*]}"
  else
    skip "remoção de: $*"
  fi
}

setup_rpmfusion() {
  local fv repo todo=()
  fv=$(rpm -E %fedora)
  for repo in free nonfree; do
    if pkg_installed "rpmfusion-${repo}-release"; then
      skip "RPM Fusion ${repo}"
    else
      todo+=("https://mirrors.rpmfusion.org/${repo}/fedora/rpmfusion-${repo}-release-${fv}.noarch.rpm")
    fi
  done
  if ((${#todo[@]})); then
    log "Adicionando RPM Fusion"
    dnf install -y "${todo[@]}"
    ok "RPM Fusion adicionado"
  fi
}

# Retorna: nvidia | other (AMD/Intel sem NVIDIA) | unknown
detect_gpu() {
  local gpus
  gpus=$(lspci -nn 2>/dev/null | grep -iE 'vga|3d controller|display controller' || true)
  if grep -qi 'nvidia' <<<"$gpus"; then
    echo nvidia
  elif grep -qiE 'amd|\bati\b|radeon|intel' <<<"$gpus"; then
    echo other
  else
    echo unknown
  fi
}

setup_secure_boot() {
  install_pkgs mokutil

  if ! mokutil --sb-state 2>/dev/null | grep -qi 'SecureBoot enabled'; then
    skip "Secure Boot desativado (nada a fazer)"
    return
  fi

  if [[ -f $MOK_KEY ]]; then
    skip "chave MOK ($MOK_KEY)"
  else
    log "Gerando chave para assinar módulos (kmodgenca)"
    kmodgenca -a
    ok "Chave gerada"
  fi

  if mokutil --test-key "$MOK_KEY" 2>/dev/null | grep -q 'is already enrolled'; then
    skip "chave MOK já registrada na firmware"
  else
    warn "Defina uma senha agora e anote. Ela será pedida na próxima inicialização."
    mokutil --import "$MOK_KEY"
    NEED_REBOOT=1
    ok "Registro da chave agendado"
  fi
}

build_nvidia_module() {
  local kver
  kver=$(uname -r)
  if modinfo -k "$kver" nvidia >/dev/null 2>&1; then
    skip "módulo nvidia compilado para $kver"
    return
  fi
  log "Compilando módulo nvidia para $kver (pode levar alguns minutos)"
  akmods --force --kernel "$kver"
  ok "Módulo nvidia compilado e assinado"
}

install_nvidia() {
  install_pkgs "${NVIDIA_PKGS[@]}"

  if grubby --info=DEFAULT 2>/dev/null | grep -q 'nvidia-drm.modeset=1'; then
    skip "argumento de kernel nvidia-drm.modeset=1"
  else
    log "Adicionando nvidia-drm.modeset=1 ao kernel"
    grubby --update-kernel=ALL --args="nvidia-drm.modeset=1"
    ok "nvidia-drm.modeset=1 adicionado"
  fi

  setup_secure_boot
  build_nvidia_module
}

main() {
  install_pkgs pciutils
  setup_rpmfusion
  remove_prefixes "${REMOVE_PKGS[@]}"

  case $(detect_gpu) in
    nvidia)
      log "GPU NVIDIA detectada"
      install_nvidia
      ;;
    other)
      log "GPU AMD/Intel detectada e nenhuma NVIDIA — driver NVIDIA não será instalado"
      ;;
    unknown)
      warn "GPU não identificada — instalando driver NVIDIA por padrão"
      install_nvidia
      ;;
  esac

  echo
  if ((NEED_REBOOT)); then
    warn "Reinicie o computador. Na tela azul 'MOK Manager': Enroll MOK → Continue → Yes → digite a senha → Reboot."
  fi
  ok "Concluído. Após reiniciar, confira o driver com: nvidia-smi"
}

main "$@"
