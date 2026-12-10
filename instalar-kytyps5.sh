#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# KytyPS5-Native (AMD BC-250) - Script Toolkit Instalador
# Suporta: Bazzite (rpm-ostree) e CachyOS/Arch (Limine e systemd-boot)
# Bloqueia GRUB com segurança para evitar falhas de boot.
# ==============================================================================

readonly SCRIPT_VERSION="1.0.0"
readonly DOWNLOAD_URL="https://github.com/MastaG/KytyPS5-Native/releases/latest/download/KytyPS5-Native-x86_64.AppImage"
readonly BC250_REPO_NAME="bc250-emulators"
readonly BC250_REPO_URL="https://github.com/MastaG/bc250-emulators/releases/download/repo"
BC250_PKG="${BC250_PKG:-kytyps5-native-git}"

APP_DIR="${APP_DIR:-$HOME/Applications}"
GAMES_DIR="${GAMES_DIR:-$HOME/Games/PS5}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
LIMINE_CONF="${LIMINE_CONF:-/etc/default/limine}"
SDBOOT_CONF="${SDBOOT_CONF:-/etc/sdboot-manage.conf}"
GRUB_CONF="${GRUB_CONF:-/etc/default/grub}"
PACMAN_CONF="${PACMAN_CONF:-/etc/pacman.conf}"

DRY_RUN=false
AUTO_YES=false
DOCTOR_ONLY=false
INSTALL_HELPER_ONLY=false
OPT_EOP_MODE="ask" # ask | yes | no
TEMP_APP_CLEANUP=""

# ------------------------------------------------------------------------------
# Helpers de saída
# ------------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
    C_CYAN=$'\033[36m'
else
    C_RESET=""
    C_BOLD=""
    C_GREEN=""
    C_YELLOW=""
    C_RED=""
    C_CYAN=""
fi

info()  { printf '%s[INFO]%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok()    { printf '%s[OK]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()  { printf '%s[AVISO]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
error() { printf '%s[ERRO]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }

run_cmd() {
    if [[ "$DRY_RUN" == true ]]; then
        printf '%s[DRY-RUN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*"
        return 0
    fi
    "$@"
}

show_help() {
    cat <<EOF
Instalador Automatizado KytyPS5-Native (AMD BC-250) v${SCRIPT_VERSION}

Uso:
  $(basename "$0") [opções]

Opções:
  -h, --help            Exibe esta ajuda e sai
  -y, --yes             Modo não interativo (pula confirmações e usa padrões)
      --doctor          Baixa o AppImage temporário e roda apenas --doctor
      --install-helper  Baixa o AppImage temporário e roda apenas --install-helper
      --eop             Ativa amdgpu.bc250_gfx_eop_events=2 sem perguntar
      --no-eop          Não ativa amdgpu.bc250_gfx_eop_events=2 (padrão)
      --games-dir DIR   Define o diretório de jogos (padrão: ~/Games/PS5)
      --app-dir DIR     Define o diretório do AppImage (padrão: ~/Applications)
      --dry-run         Simula as etapas sem alterar o sistema ou baixar arquivos
EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                show_help
                exit 0
                ;;
            -y|--yes)
                AUTO_YES=true
                shift
                ;;
            --doctor)
                DOCTOR_ONLY=true
                shift
                ;;
            --install-helper)
                INSTALL_HELPER_ONLY=true
                shift
                ;;
            --eop)
                OPT_EOP_MODE="yes"
                shift
                ;;
            --no-eop)
                OPT_EOP_MODE="no"
                shift
                ;;
            --games-dir)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    error "A opção --games-dir exige um caminho."
                    exit 1
                fi
                GAMES_DIR="$2"
                shift 2
                ;;
            --app-dir)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    error "A opção --app-dir exige um caminho."
                    exit 1
                fi
                APP_DIR="$2"
                shift 2
                ;;
            --dry-run)
                DRY_RUN=true
                shift
                ;;
            *)
                error "Opção desconhecida: $1"
                show_help
                exit 1
                ;;
        esac
    done
}

# Reabre em terminal gráfico apenas quando executado via duplo-clique (sem TTY e sem pipe em stdin)
relaunch_in_terminal_if_needed() {
    if [[ ! -t 0 && ! -t 1 && ! -p /dev/stdin ]] && [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]]; then
        local term
        for term in konsole gnome-terminal ptyxis xfce4-terminal kitty alacritty xterm; do
            if command -v "$term" &>/dev/null; then
                exec "$term" -e bash -c '"$1" "${@:2}"; echo ""; read -r -p "Pressione ENTER para fechar..."' _ "$0" "$@"
            fi
        done
    fi
}

# ------------------------------------------------------------------------------
# Detecção de SO, pacote pacman e bootloader
# ------------------------------------------------------------------------------
detect_os() {
    local id="" id_like="" pretty_name="Desconhecido"
    if [[ -f "$OS_RELEASE_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$OS_RELEASE_FILE"
        id="${ID:-}"
        id_like="${ID_LIKE:-}"
        pretty_name="${PRETTY_NAME:-$id}"
    fi

    if [[ "$id" == "bazzite" ]] || command -v rpm-ostree &>/dev/null; then
        echo "bazzite|$pretty_name"
    elif [[ "$id" == "cachyos" ]] || [[ "$id_like" == *"arch"* ]]; then
        echo "arch|$pretty_name"
    else
        echo "unsupported|$pretty_name"
    fi
}

is_pacman_kyty_installed() {
    command -v pacman &>/dev/null && {
        pacman -Qi kytyps5-native-git &>/dev/null || pacman -Qi kytyps5-native &>/dev/null
    }
}

configure_mastag_pacman_repo() {
    if grep -qE "^\[${BC250_REPO_NAME}\]" "$PACMAN_CONF" 2>/dev/null; then
        info "Repositório [$BC250_REPO_NAME] já está configurado em $PACMAN_CONF."
        return 0
    fi

    info "Configurando repositório [$BC250_REPO_NAME] do MastaG em $PACMAN_CONF..."
    backup_file "$PACMAN_CONF"

    if [[ "$DRY_RUN" == true ]]; then
        printf '%s[DRY-RUN]%s Adicionaria [%s] (%s) em %s\n' "$C_YELLOW" "$C_RESET" "$BC250_REPO_NAME" "$BC250_REPO_URL" "$PACMAN_CONF"
        return 0
    fi

    printf '\n[%s]\nSigLevel = Optional TrustAll\nServer = %s\n' "$BC250_REPO_NAME" "$BC250_REPO_URL" | sudo tee -a "$PACMAN_CONF" >/dev/null
    ok "Repositório [$BC250_REPO_NAME] adicionado em $PACMAN_CONF."
}

install_kyty_via_pacman() {
    local -a pacman_flags=(-Syu --needed --noconfirm)

    info "Sincronizando pacotes e instalando '$BC250_PKG' via pacman..."
    run_cmd sudo pacman "${pacman_flags[@]}" "$BC250_PKG"
}

detect_arch_bootloader() {
    if [[ -f "$LIMINE_CONF" ]] && command -v limine-mkinitcpio &>/dev/null; then
        echo "limine"
    elif [[ -f "$SDBOOT_CONF" ]] && command -v sdboot-manage &>/dev/null; then
        echo "systemd-boot"
    elif [[ -f "$GRUB_CONF" ]] || command -v grub-mkconfig &>/dev/null; then
        echo "grub"
    else
        echo "unknown"
    fi
}

# Verifica se o parâmetro já existe como token completo em uma linha não comentada
config_has_param() {
    local file="$1"
    local param="$2"
    awk -v p="$param" '
        /^[[:space:]]*#/ { next }
        {
            # Remove aspas para tokenizar opções de kernel
            line = $0
            gsub(/["'\'']/, " ", line)
            n = split(line, tokens, /[[:space:]]+/)
            for (i = 1; i <= n; i++) {
                if (tokens[i] == p) {
                    found = 1
                    exit 0
                }
            }
        }
        END { exit(found ? 0 : 1) }
    ' "$file"
}

# Adiciona parâmetro com segurança em arquivo de configuração estilo VAR="..." ou VAR+='...'
append_param_to_config() {
    local file="$1"
    local key_regex="$2"
    local default_prefix="$3"
    local param="$4"

    if config_has_param "$file" "$param"; then
        info "Parâmetro já presente em $file: $param"
        return 0
    fi

    if [[ "$DRY_RUN" == true ]]; then
        printf '%s[DRY-RUN]%s Adicionaria "%s" em %s\n' "$C_YELLOW" "$C_RESET" "$param" "$file"
        return 0
    fi

    local tmp_file
    tmp_file="$(mktemp)"
    KEY_RE="$key_regex" PARAM_VAL="$param" awk '
        BEGIN {
            updated = 0
            key_re = ENVIRON["KEY_RE"]
            param = ENVIRON["PARAM_VAL"]
        }
        !updated && $0 ~ key_re && $0 !~ /^[[:space:]]*#/ {
            if ($0 ~ /"[[:space:]]*$/) {
                sub(/"[[:space:]]*$/, " " param "\"")
                updated = 1
            } else if ($0 ~ /'\''[[:space:]]*$/) {
                sub(/'\''[[:space:]]*$/, " " param "'\''")
                updated = 1
            }
        }
        { print }
        END {
            if (!updated) {
                exit 42
            }
        }
    ' "$file" > "$tmp_file" || {
        local rc=$?
        if [[ $rc -eq 42 ]]; then
            cp "$file" "$tmp_file"
            printf '%s"%s"\n' "$default_prefix" "$param" >> "$tmp_file"
        else
            rm -f "$tmp_file"
            return $rc
        fi
    }

    sudo cp "$tmp_file" "$file"
    rm -f "$tmp_file"
    ok "Adicionado em $file: $param"
}

backup_file() {
    local file="$1"
    local stamp
    stamp="$(date +%Y%m%d-%H%M%S)"
    local backup="${file}.bak.${stamp}"
    if [[ "$DRY_RUN" == true ]]; then
        printf '%s[DRY-RUN]%s Criaria backup %s\n' "$C_YELLOW" "$C_RESET" "$backup"
        return 0
    fi
    sudo cp -a "$file" "$backup"
    info "Backup criado: $backup"
}

text_has_param() {
    local text="$1"
    local param="$2"
    awk -v p="$param" '
        {
            line = $0
            gsub(/["'\'']/, " ", line)
            n = split(line, tokens, /[[:space:]]+/)
            for (i = 1; i <= n; i++) {
                if (tokens[i] == p) {
                    found = 1
                    exit 0
                }
            }
        }
        END { exit(found ? 0 : 1) }
    ' <<< "$text"
}

confirm_kernel_params() {
    local target_desc="$1"
    shift
    local -a missing=("$@")
    local p

    echo ""
    info "Os seguintes parâmetros precisam ser adicionados em ${target_desc}:"
    for p in "${missing[@]}"; do
        echo "  + $p"
    done

    if [[ "$AUTO_YES" == true ]]; then
        info "Confirmação automática (-y/--yes) ativada."
        return 0
    fi

    local tty_dev="${TTY_DEVICE:-/dev/tty}"
    local reply=""
    if [[ -r "$tty_dev" ]]; then
        read -r -p "Deseja aplicar estes parâmetros agora? [S/n]: " reply <"$tty_dev" || true
    else
        read -r -p "Deseja aplicar estes parâmetros agora? [S/n]: " reply || true
    fi

    if [[ "$reply" =~ ^[nN]$ ]]; then
        warn "Alteração de parâmetros de kernel recusada pelo usuário. Nenhuma modificação foi feita no bootloader."
        exit 0
    fi
}

apply_kernel_params_bazzite() {
    local -a params=("$@")
    local -a missing=()
    local current_kargs="" p

    if command -v rpm-ostree &>/dev/null; then
        current_kargs="$(rpm-ostree kargs 2>/dev/null || true)"
    fi
    if [[ -z "$current_kargs" ]] && [[ -r /proc/cmdline ]]; then
        current_kargs="$(cat /proc/cmdline)"
    fi

    for p in "${params[@]}"; do
        if ! text_has_param "$current_kargs" "$p"; then
            missing+=("$p")
        fi
    done

    if [[ ${#missing[@]} -eq 0 ]]; then
        ok "Todos os parâmetros de kernel já estão aplicados no Bazzite (rpm-ostree). Pulando alteração."
        return 0
    fi

    confirm_kernel_params "Bazzite (rpm-ostree)" "${missing[@]}"

    local -a kargs_cmd=()
    for p in "${missing[@]}"; do
        kargs_cmd+=("--append-if-missing=$p")
    done
    info "Aplicando parâmetros de kernel via rpm-ostree..."
    run_cmd sudo rpm-ostree kargs "${kargs_cmd[@]}"
}

apply_kernel_params_limine() {
    local -a params=("$@")
    local -a missing=()
    local p

    info "Bootloader Limine detectado ($LIMINE_CONF)."
    for p in "${params[@]}"; do
        if ! config_has_param "$LIMINE_CONF" "$p"; then
            missing+=("$p")
        fi
    done

    if [[ ${#missing[@]} -eq 0 ]]; then
        ok "Todos os parâmetros de kernel já estão configurados em $LIMINE_CONF. Pulando alteração do bootloader."
        return 0
    fi

    confirm_kernel_params "$LIMINE_CONF" "${missing[@]}"
    backup_file "$LIMINE_CONF"
    for p in "${missing[@]}"; do
        append_param_to_config "$LIMINE_CONF" '^[[:space:]]*KERNEL_CMDLINE\[default\]' 'KERNEL_CMDLINE[default]+=' "$p"
    done
    info "Atualizando imagens de boot do Limine..."
    run_cmd sudo limine-mkinitcpio
}

apply_kernel_params_sdboot() {
    local -a params=("$@")
    local -a missing=()
    local p

    info "Bootloader systemd-boot detectado ($SDBOOT_CONF)."
    for p in "${params[@]}"; do
        if ! config_has_param "$SDBOOT_CONF" "$p"; then
            missing+=("$p")
        fi
    done

    if [[ ${#missing[@]} -eq 0 ]]; then
        ok "Todos os parâmetros de kernel já estão configurados em $SDBOOT_CONF. Pulando alteração do bootloader."
        return 0
    fi

    confirm_kernel_params "$SDBOOT_CONF" "${missing[@]}"
    backup_file "$SDBOOT_CONF"
    for p in "${missing[@]}"; do
        append_param_to_config "$SDBOOT_CONF" '^[[:space:]]*LINUX_OPTIONS=' 'LINUX_OPTIONS=' "$p"
    done
    info "Regenerando entradas do systemd-boot..."
    run_cmd sudo sdboot-manage gen
}

download_temp_appimage() {
    local prefix="$1"
    if ! command -v curl &>/dev/null; then
        error "Comando 'curl' não encontrado. Instale o curl e tente novamente."
        exit 1
    fi

    local target_app="/tmp/KytyPS5-Native-${prefix}-$$.AppImage"
    TEMP_APP_CLEANUP="$target_app"
    trap '[[ -n "${TEMP_APP_CLEANUP:-}" ]] && rm -f "$TEMP_APP_CLEANUP" "${TEMP_APP_CLEANUP}.tmp"' EXIT

    info "Baixando versão mais recente do KytyPS5-Native em arquivo temporário..."
    curl -fL --progress-bar "$DOWNLOAD_URL" -o "${target_app}.tmp"
    mv "${target_app}.tmp" "$target_app"
    chmod +x "$target_app"
}

run_doctor_only() {
    info "Modo --doctor ativado: verificando saúde da configuração..."
    download_temp_appimage "doctor"

    echo ""
    info "Executando --doctor..."
    "$TEMP_APP_CLEANUP" --doctor
}

run_install_helper_only() {
    info "Modo --install-helper ativado: configurando serviços do sistema..."
    download_temp_appimage "helper"

    echo ""
    info "Executando --install-helper..."
    run_cmd "$TEMP_APP_CLEANUP" --install-helper
}

# ------------------------------------------------------------------------------
# Fluxo principal
# ------------------------------------------------------------------------------
main() {
    parse_args "$@"
    relaunch_in_terminal_if_needed "$@"

    echo "====================================================="
    printf '%s  Instalador Automatizado KytyPS5-Native (BC-250)%s\n' "$C_BOLD" "$C_RESET"
    echo "====================================================="
    echo ""

    if [[ "$DOCTOR_ONLY" == true ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            warn "Modo --dry-run ativado: nenhuma alteração persistente será aplicada."
            echo ""
        fi
        run_doctor_only
        return 0
    fi

    if [[ "$INSTALL_HELPER_ONLY" == true ]]; then
        if [[ "$DRY_RUN" == true ]]; then
            warn "Modo --dry-run ativado: nenhuma alteração persistente será aplicada."
            echo ""
        fi
        run_install_helper_only
        return 0
    fi

    if [[ "$DRY_RUN" == false ]] && [[ "$AUTO_YES" == false ]]; then
        echo "Deseja executar primeiro em modo simulação (--dry-run)?"
        echo "(Recomendado para verificar se vai executar tudo certo antes de alterar o sistema)"
        local tty_dev="${TTY_DEVICE:-/dev/tty}"
        local opt_dry=""
        if [[ -r "$tty_dev" ]]; then
            read -r -p "Ativar modo --dry-run? [s/N]: " opt_dry <"$tty_dev" || true
        else
            read -r -p "Ativar modo --dry-run? [s/N]: " opt_dry || true
        fi
        if [[ "$opt_dry" =~ ^[sSyY]$ ]]; then
            DRY_RUN=true
        fi
        echo ""
    fi

    if [[ "$DRY_RUN" == true ]]; then
        warn "Modo --dry-run ativado: nenhuma alteração persistente será aplicada."
        echo ""
    fi

    local -a kernel_params=(
        "ttm.pages_limit=3670016"
        "amdgpu.sched_policy=2"
        "amdgpu.vm_update_mode=0"
        "amdgpu.cwsr_enable=0"
    )

    # Pergunta sobre o parâmetro opcional da GPU
    local use_eop="no"
    if [[ "$OPT_EOP_MODE" == "yes" ]]; then
        use_eop="yes"
    elif [[ "$OPT_EOP_MODE" == "no" ]] || [[ "$AUTO_YES" == true ]]; then
        use_eop="no"
    else
        echo "Deseja ativar o parâmetro experimental de interrupções da GPU?"
        echo "(amdgpu.bc250_gfx_eop_events=2 - opcional, requer kernel linux-cachyos-bc250)"
        local tty_dev="${TTY_DEVICE:-/dev/tty}"
        local opt_eop=""
        if [[ -r "$tty_dev" ]]; then
            read -r -p "Ativar parâmetro opcional? [s/N]: " opt_eop <"$tty_dev" || true
        else
            read -r -p "Ativar parâmetro opcional? [s/N]: " opt_eop || true
        fi
        if [[ "$opt_eop" =~ ^[sSyY]$ ]]; then
            use_eop="yes"
        fi
    fi

    if [[ "$use_eop" == "yes" ]]; then
        kernel_params+=("amdgpu.bc250_gfx_eop_events=2")
        info "Parâmetro experimental incluído: amdgpu.bc250_gfx_eop_events=2"
    else
        info "Mantendo apenas os parâmetros padrão recomendados."
    fi
    echo ""

    # 1. Identificar SO, pacman e bootloader
    local os_info os_type pretty_name pacman_installed=false
    os_info="$(detect_os)"
    os_type="${os_info%%|*}"
    pretty_name="${os_info#*|}"

    info "[1/4] Detectando sistema operacional ($pretty_name)..."

    case "$os_type" in
        bazzite)
            info "Bazzite / Sistema Imutável detectado."
            apply_kernel_params_bazzite "${kernel_params[@]}"
            ;;
        arch)
            info "CachyOS / Base Arch detectado."
            if is_pacman_kyty_installed; then
                pacman_installed=true
                ok "Pacote 'kytyps5-native-git' detectado via pacman!"
                info "Modo apenas configuração ativado (atalhos pulados e AppImage temporário removido ao final)."
            fi

            local bootloader
            bootloader="$(detect_arch_bootloader)"
            case "$bootloader" in
                limine)
                    apply_kernel_params_limine "${kernel_params[@]}"
                    ;;
                systemd-boot)
                    apply_kernel_params_sdboot "${kernel_params[@]}"
                    ;;
                grub)
                    echo "====================================================="
                    error "Bootloader GRUB detectado!"
                    echo "Este script não aplica parâmetros no GRUB por segurança."
                    echo "Configure manualmente ou utilize Limine / systemd-boot."
                    echo "====================================================="
                    exit 1
                    ;;
                *)
                    error "Bootloader não reconhecido. Abortando por segurança."
                    exit 1
                    ;;
            esac
            ;;
        *)
            error "Sistema operacional não suportado ($pretty_name)."
            echo "Este script foi feito apenas para Bazzite e CachyOS/Arch."
            exit 1
            ;;
    esac

    # 2. Definir destino e baixar a última versão do AppImage
    echo ""
    info "[2/4] Baixando a versão mais recente do KytyPS5-Native..."

    if ! command -v curl &>/dev/null; then
        error "Comando 'curl' não encontrado. Instale o curl e tente novamente."
        exit 1
    fi

    local target_app="" app_path="$APP_DIR/KytyPS5-Native-x86_64.AppImage"
    if [[ "$DRY_RUN" == true ]] || [[ "$pacman_installed" == true ]]; then
        target_app="/tmp/KytyPS5-Native-temp-$$.AppImage"
        TEMP_APP_CLEANUP="$target_app"
        trap '[[ -n "${TEMP_APP_CLEANUP:-}" ]] && rm -f "$TEMP_APP_CLEANUP" "${TEMP_APP_CLEANUP}.tmp"' EXIT
    else
        mkdir -p "$APP_DIR"
        target_app="$app_path"
    fi

    curl -fL --progress-bar "$DOWNLOAD_URL" -o "${target_app}.tmp"
    mv "${target_app}.tmp" "$target_app"
    chmod +x "$target_app"
    ok "AppImage pronto em: $target_app"

    # 3. Preparar pasta de jogos e rodar --install-helper
    echo ""
    info "[3/4] Configurando serviços do sistema (--install-helper)..."
    run_cmd mkdir -p "$GAMES_DIR"

    if command -v findmnt &>/dev/null && [[ "$(findmnt -n -o FSTYPE -T "$GAMES_DIR" 2>/dev/null || true)" == "btrfs" ]]; then
        if command -v chattr &>/dev/null; then
            run_cmd chattr +m "$GAMES_DIR" 2>/dev/null || true
            info "Compressão Btrfs desativada em $GAMES_DIR."
        fi
    fi

    run_cmd "$target_app" --install-helper

    # 4. Rodar diagnóstico (--doctor) e gerenciar atalhos/limpeza
    echo ""
    info "[4/4] Executando verificação do sistema (--doctor)..."
    "$target_app" --doctor || warn "O --doctor reportou avisos (normal antes de reiniciar o sistema)."

    local installed_via_pacman_now=false
    if [[ "$pacman_installed" == false ]] && command -v pacman &>/dev/null; then
        echo ""
        info "Qual versão do emulador deseja manter?"
        echo "  1) Instalar via repositório '${BC250_REPO_NAME}' do MastaG (pacman) e remover o AppImage [Padrão]"
        echo "  2) Manter apenas o AppImage em: $app_path"

        local choice="1"
        if [[ "$AUTO_YES" == true ]]; then
            info "Flag -y/--yes ativa: selecionando instalação via pacman (opção 1)."
        else
            local tty_dev="${TTY_DEVICE:-/dev/tty}"
            local reply=""
            if [[ -r "$tty_dev" ]]; then
                read -r -p "Escolha [1/2] (padrão: 1): " reply <"$tty_dev" || true
            else
                read -r -p "Escolha [1/2] (padrão: 1): " reply || true
            fi
            if [[ "$reply" == "2" ]]; then
                choice="2"
            fi
        fi

        if [[ "$choice" == "1" ]]; then
            configure_mastag_pacman_repo
            install_kyty_via_pacman
            run_cmd rm -f "$app_path"
            pacman_installed=true
            installed_via_pacman_now=true
        else
            info "Mantendo a versão AppImage em $app_path."
        fi
    fi

    echo ""
    echo "====================================================="
    ok "Configuração concluída com sucesso!"
    echo "  1. REINICIE o computador para ativar os parâmetros de kernel e grupos."
    echo "  2. Coloque seus jogos em: $GAMES_DIR"

    if [[ "$DRY_RUN" == true ]]; then
        rm -f "$target_app"
        echo "  3. AppImage temporário removido (modo --dry-run)."
        if [[ "$pacman_installed" == true ]]; then
            echo "  4. Para adicionar jogos à Steam, use o comando nativo do pacote:"
            echo "     kytyps5-steam-sync"
        else
            echo "  4. Para adicionar seus jogos à Steam (após instalar), rode:"
            echo "     $app_path --add-shortcuts \"$GAMES_DIR\""
        fi
    elif [[ "$pacman_installed" == true ]]; then
        if [[ "$installed_via_pacman_now" == false ]]; then
            rm -f "$target_app"
        fi
        if [[ "$installed_via_pacman_now" == true ]]; then
            echo "  3. KytyPS5-Native instalado via pacman (${BC250_PKG}) e AppImage removido."
        else
            echo "  3. AppImage temporário removido (mantendo sua instalação via pacman)."
        fi
        echo "  4. Para adicionar jogos à Steam, use o comando nativo do pacote:"
        echo "     kytyps5-steam-sync"
    else
        echo "  3. Para adicionar seus jogos à Steam, rode:"
        echo "     $app_path --add-shortcuts \"$GAMES_DIR\""
    fi
    echo "====================================================="
}

if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
