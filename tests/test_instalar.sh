#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT_DIR/instalar-kytyps5.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

assert_eq() {
    local expected="$1"
    local actual="$2"
    local msg="$3"
    if [[ "$expected" == "$actual" ]]; then
        printf '[PASS] %s\n' "$msg"
        ((PASS++)) || true
    else
        printf '[FAIL] %s (esperado: "%s", obtido: "%s")\n' "$msg" "$expected" "$actual" >&2
        ((FAIL++)) || true
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="$3"
    if grep -qF -- "$needle" <<< "$haystack"; then
        printf '[PASS] %s\n' "$msg"
        ((PASS++)) || true
    else
        printf '[FAIL] %s (não encontrou "%s")\n' "$msg" "$needle" >&2
        ((FAIL++)) || true
    fi
}

# 1. Sintaxe
bash -n "$SCRIPT"
printf '[PASS] bash -n sintaxe válida\n'
((PASS++)) || true

# 2. --help
help_out="$("$SCRIPT" --help)"
assert_contains "$help_out" "--dry-run" "--help lista opção --dry-run"
assert_contains "$help_out" "--eop" "--help lista opção --eop"
assert_contains "$help_out" "--doctor" "--help lista opção --doctor"
assert_contains "$help_out" "--install-helper" "--help lista opção --install-helper"

# Carrega funções do script sem executar main
# shellcheck disable=SC1090
source "$SCRIPT"

# Mock binários em PATH isolado
MOCK_BIN="$TMP_DIR/bin"
mkdir -p "$MOCK_BIN"
cat > "$MOCK_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
"$@"
EOF
cat > "$MOCK_BIN/curl" <<'EOF'
#!/usr/bin/env bash
out=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o)
            out="$2"
            shift 2
            ;;
        *)
            shift
            ;;
    esac
done
cat > "$out" <<'APP'
#!/usr/bin/env bash
echo "MOCK_APPIMAGE_EXEC: $*"
APP
chmod +x "$out"
EOF
chmod +x "$MOCK_BIN/sudo" "$MOCK_BIN/curl"
export PATH="$MOCK_BIN:/usr/bin:/bin"

# 3. detect_os
cat > "$TMP_DIR/os-cachyos" <<'EOF'
ID=cachyos
ID_LIKE=arch
PRETTY_NAME="CachyOS Linux"
EOF
OS_RELEASE_FILE="$TMP_DIR/os-cachyos"
assert_eq "arch|CachyOS Linux" "$(detect_os)" "detect_os reconhece CachyOS"

cat > "$TMP_DIR/os-ubuntu" <<'EOF'
ID=ubuntu
ID_LIKE=debian
PRETTY_NAME="Ubuntu 24.04"
EOF
OS_RELEASE_FILE="$TMP_DIR/os-ubuntu"
assert_eq "unsupported|Ubuntu 24.04" "$(detect_os)" "detect_os rejeita Ubuntu"

cat > "$TMP_DIR/os-bazzite" <<'EOF'
ID=bazzite
PRETTY_NAME="Bazzite"
EOF
OS_RELEASE_FILE="$TMP_DIR/os-bazzite"
assert_eq "bazzite|Bazzite" "$(detect_os)" "detect_os reconhece Bazzite"

# 4. append_param_to_config no Limine
LIMINE_TEST="$TMP_DIR/limine"
cat > "$LIMINE_TEST" <<'EOF'
# Limine config
KERNEL_CMDLINE[default]+="quiet splash"
EOF
DRY_RUN=false
append_param_to_config "$LIMINE_TEST" '^[[:space:]]*KERNEL_CMDLINE\[default\]' 'KERNEL_CMDLINE[default]+=' "ttm.pages_limit=3670016"
append_param_to_config "$LIMINE_TEST" '^[[:space:]]*KERNEL_CMDLINE\[default\]' 'KERNEL_CMDLINE[default]+=' "amdgpu.cwsr_enable=0"
# Não deve duplicar
append_param_to_config "$LIMINE_TEST" '^[[:space:]]*KERNEL_CMDLINE\[default\]' 'KERNEL_CMDLINE[default]+=' "amdgpu.cwsr_enable=0"

limine_content="$(cat "$LIMINE_TEST")"
assert_eq 'KERNEL_CMDLINE[default]+="quiet splash ttm.pages_limit=3670016 amdgpu.cwsr_enable=0"' "$(grep '^KERNEL_CMDLINE' "$LIMINE_TEST")" "Limine preserva aspas e evita duplicação"

# 5. append_param_to_config no systemd-boot
SDBOOT_TEST="$TMP_DIR/sdboot-manage.conf"
cat > "$SDBOOT_TEST" <<'EOF'
LINUX_OPTIONS="zswap.enabled=0 quiet"
EOF
append_param_to_config "$SDBOOT_TEST" '^[[:space:]]*LINUX_OPTIONS=' 'LINUX_OPTIONS=' "amdgpu.sched_policy=2"
assert_eq 'LINUX_OPTIONS="zswap.enabled=0 quiet amdgpu.sched_policy=2"' "$(cat "$SDBOOT_TEST")" "systemd-boot preserva aspas corretamente"

# 6. Token boundary: amdgpu.cwsr_enable=00 não deve satisfazer amdgpu.cwsr_enable=0
BOUNDARY_TEST="$TMP_DIR/boundary"
echo 'LINUX_OPTIONS="amdgpu.cwsr_enable=00"' > "$BOUNDARY_TEST"
if config_has_param "$BOUNDARY_TEST" "amdgpu.cwsr_enable=0"; then
    printf '[FAIL] config_has_param deu falso positivo em substring\n' >&2
    ((FAIL++)) || true
else
    printf '[PASS] config_has_param respeita fronteira de token\n'
    ((PASS++)) || true
fi

# 7. Fluxo --dry-run com GRUB deve falhar com segurança
cat > "$TMP_DIR/grub" <<'EOF'
GRUB_DEFAULT=0
EOF
set +e
OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
LIMINE_CONF="$TMP_DIR/nao-existe-limine" \
SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
GRUB_CONF="$TMP_DIR/grub" \
"$SCRIPT" --dry-run --yes --no-eop >"$TMP_DIR/grub.out" 2>&1
grub_rc=$?
set -e
if [[ $grub_rc -ne 0 ]]; then
    printf '[PASS] GRUB aborta com código de erro (%d)\n' "$grub_rc"
    ((PASS++)) || true
else
    printf '[FAIL] GRUB deveria abortar com erro\n' >&2
    ((FAIL++)) || true
fi

# 8. Fluxo --dry-run CachyOS + Limine + pacman kytyps5-native-git
cat > "$MOCK_BIN/limine-mkinitcpio" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$MOCK_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "-Qi" && "$2" == "kytyps5-native-git" ]]; then
    exit 0
fi
exit 1
EOF
chmod +x "$MOCK_BIN/limine-mkinitcpio" "$MOCK_BIN/pacman"

dry_out="$(
    OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
    LIMINE_CONF="$LIMINE_TEST" \
    SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
    GRUB_CONF="$TMP_DIR/nao-existe-grub" \
    "$SCRIPT" --dry-run --yes --eop
)"
assert_contains "$dry_out" "kytyps5-native-git" "Dry-run detecta pacote pacman"
assert_contains "$dry_out" "amdgpu.bc250_gfx_eop_events=2" "Dry-run inclui --eop"
assert_contains "$dry_out" "MOCK_APPIMAGE_EXEC: --doctor" "Dry-run executa --doctor real do AppImage em /tmp"
assert_contains "$dry_out" "AppImage temporário removido (modo --dry-run)" "Dry-run remove AppImage temporário ao final"

# 9. --doctor --dry-run executa apenas verificação de saúde
doctor_out="$("$SCRIPT" --doctor --dry-run)"
assert_contains "$doctor_out" "Modo --doctor ativado" "--doctor ativa modo de diagnóstico"
assert_contains "$doctor_out" "MOCK_APPIMAGE_EXEC: --doctor" "--doctor executa o AppImage com --doctor"
if grep -qF -- "--install-helper" <<< "$doctor_out"; then
    printf '[FAIL] --doctor não deveria executar --install-helper\n' >&2
    ((FAIL++)) || true
else
    printf '[PASS] --doctor não executa --install-helper\n'
    ((PASS++)) || true
fi

# 10. Pré-verificação pula bootloader quando todos os parâmetros já existem
LIMINE_FULL="$TMP_DIR/limine-full"
cat > "$LIMINE_FULL" <<'EOF'
KERNEL_CMDLINE[default]+="quiet ttm.pages_limit=3670016 amdgpu.sched_policy=2 amdgpu.vm_update_mode=0 amdgpu.cwsr_enable=0"
EOF
skip_out="$(
    OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
    LIMINE_CONF="$LIMINE_FULL" \
    SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
    GRUB_CONF="$TMP_DIR/nao-existe-grub" \
    "$SCRIPT" --dry-run --no-eop
)"
assert_contains "$skip_out" "Todos os parâmetros de kernel já estão configurados" "Pré-verificação pula bootloader quando parâmetros já existem"

# 11. Confirmação interativa recusa alteração quando usuário digita 'n'
decline_out="$(
    printf 'n\nn\n' | \
    TTY_DEVICE=/dev/stdin \
    OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
    LIMINE_CONF="$LIMINE_TEST" \
    SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
    GRUB_CONF="$TMP_DIR/nao-existe-grub" \
    "$SCRIPT" --dry-run 2>&1
)"
assert_contains "$decline_out" "Alteração de parâmetros de kernel recusada" "Confirmação interativa cancela quando usuário responde n"

# 12. configure_mastag_pacman_repo adiciona bloco sem duplicar
PACMAN_CONF_TEST="$TMP_DIR/pacman.conf"
cat > "$PACMAN_CONF_TEST" <<'EOF'
[options]
HoldPkg = pacman glibc
EOF
PACMAN_CONF="$PACMAN_CONF_TEST"
DRY_RUN=false
configure_mastag_pacman_repo
configure_mastag_pacman_repo
repo_count="$(grep -c '^\[bc250-emulators\]' "$PACMAN_CONF_TEST")"
assert_eq "1" "$repo_count" "configure_mastag_pacman_repo adiciona [bc250-emulators] exatamente 1 vez"
assert_contains "$(cat "$PACMAN_CONF_TEST")" "https://github.com/MastaG/bc250-emulators/releases/download/repo" "URL do repositório MastaG presente"

# 13. Fluxo com pacman disponível, sem emulador instalado + -y escolhe pacman por padrão
cat > "$MOCK_BIN/pacman" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$MOCK_BIN/pacman"

auto_pacman_out="$(
    OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
    LIMINE_CONF="$LIMINE_FULL" \
    SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
    GRUB_CONF="$TMP_DIR/nao-existe-grub" \
    PACMAN_CONF="$TMP_DIR/pacman-empty.conf" \
    "$SCRIPT" --dry-run --yes --no-eop
)"
assert_contains "$auto_pacman_out" "selecionando instalação via pacman" "-y seleciona instalação via pacman como padrão"
assert_contains "$auto_pacman_out" "pacman -Syu --needed --noconfirm kytyps5-native-git" "-y executa instalação do pacote via pacman"
assert_contains "$auto_pacman_out" "kytyps5-steam-sync" "-y sugere kytyps5-steam-sync após escolha pacman"

# 14. Escolha interativa '2' mantém apenas o AppImage
keep_appimage_out="$(
    printf 'n\n2\n' | \
    TTY_DEVICE=/dev/stdin \
    OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
    LIMINE_CONF="$LIMINE_FULL" \
    SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
    GRUB_CONF="$TMP_DIR/nao-existe-grub" \
    "$SCRIPT" --dry-run
)"
assert_contains "$keep_appimage_out" "Mantendo a versão AppImage" "Opção 2 mantém o AppImage"
assert_contains "$keep_appimage_out" "--add-shortcuts" "Opção 2 sugere --add-shortcuts"

# 15. Pergunta inicial de --dry-run ativa simulação quando usuário responde 's'
prompt_dry_out="$(
    printf 's\nn\n2\n' | \
    TTY_DEVICE=/dev/stdin \
    OS_RELEASE_FILE="$TMP_DIR/os-cachyos" \
    LIMINE_CONF="$LIMINE_FULL" \
    SDBOOT_CONF="$TMP_DIR/nao-existe-sdboot" \
    GRUB_CONF="$TMP_DIR/nao-existe-grub" \
    "$SCRIPT" 2>&1
)"
assert_contains "$prompt_dry_out" "Deseja executar primeiro em modo simulação (--dry-run)?" "Pergunta inicial de --dry-run exibida"
assert_contains "$prompt_dry_out" "Modo --dry-run ativado" "Responder 's' na pergunta inicial ativa --dry-run"

# 16. --install-helper executa apenas --install-helper a partir de /tmp
helper_out="$("$SCRIPT" --install-helper)"
assert_contains "$helper_out" "Modo --install-helper ativado" "--install-helper ativa modo isolado"
assert_contains "$helper_out" "MOCK_APPIMAGE_EXEC: --install-helper" "--install-helper executa o AppImage com --install-helper"
if grep -qF -- "--doctor" <<< "$helper_out"; then
    printf '[FAIL] --install-helper não deveria executar --doctor\n' >&2
    ((FAIL++)) || true
else
    printf '[PASS] --install-helper não executa --doctor\n'
    ((PASS++)) || true
fi

helper_dry_out="$("$SCRIPT" --install-helper --dry-run)"
assert_contains "$helper_dry_out" "[DRY-RUN] /tmp/KytyPS5-Native-helper-" "--install-helper --dry-run simula execução em /tmp"
assert_contains "$helper_dry_out" "--install-helper" "--install-helper --dry-run referencia --install-helper"

echo ""
printf 'Resumo: %d passaram, %d falharam\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
