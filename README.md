# KytyPS5-Native Toolkit (AMD BC-250)

Script único autocontido (`instalar-kytyps5.sh`) para automatizar a configuração do sistema e a instalação do [**KytyPS5-Native**](https://github.com/MastaG/KytyPS5-Native) (de **MastaG**) em ambientes Linux com foco no hardware **AMD BC-250**.

## Execução rápida (comando único)

Você pode rodar o instalador diretamente pelo terminal sem clonar o repositório:

```bash
curl -fsSL https://raw.githubusercontent.com/Cavalks/kytyps5-native-toolkit/main/instalar-kytyps5.sh | bash
```

Ou baixando e executando localmente:

```bash
chmod +x instalar-kytyps5.sh
./instalar-kytyps5.sh
```

> **Dica:** Use `--dry-run` primeiro para simular todas as etapas sem alterar o sistema.

## O que o script faz

1. **Detecta o sistema operacional e o bootloader (com verificação prévia)**:
   - Verifica antes se todos os parâmetros de kernel já estão configurados; se já estiverem, **pula** a edição do bootloader.
   - Caso falte algum parâmetro, lista o que será adicionado e **solicita confirmação** antes de aplicar (pode ser pulada com `-y` / `--yes`).
   - **Bazzite / Sistemas Imutáveis** (`rpm-ostree`): aplica os parâmetros faltantes com `rpm-ostree kargs --append-if-missing=...`.
   - **CachyOS / Arch Linux**:
     - **Limine** (`/etc/default/limine` + `limine-mkinitcpio`): cria backup automático e adiciona os parâmetros em `KERNEL_CMDLINE[default]`, regenerando as imagens de boot.
     - **systemd-boot** (`/etc/sdboot-manage.conf` + `sdboot-manage`): cria backup automático e adiciona os parâmetros em `LINUX_OPTIONS`, regenerando as entradas de boot.
     - **GRUB** (`/etc/default/grub`): **bloqueado por segurança**. O script exibe um aviso e encerra antes de fazer qualquer alteração.
2. **Detecta instalação prévia via `pacman`** (`kytyps5-native-git`):
   - Se já estiver instalado via `pacman` (como no repositório [`MastaG/bc250-emulators`](https://github.com/MastaG/bc250-emulators)), o script baixa o AppImage em `/tmp`, executa apenas as configurações do sistema (`--install-helper` e `--doctor`), **pula a criação de atalhos da Steam** e **remove o AppImage temporário ao final**, mantendo o `kytyps5-steam-sync` do pacote.
   - Caso contrário, baixa a versão `latest` do AppImage para `~/Applications/KytyPS5-Native-x86_64.AppImage`.
3. **Prepara o diretório de jogos**:
   - Cria `~/Games/PS5` (ou o caminho informado via `--games-dir`) e desativa compressão Btrfs (`chattr +m`), quando aplicável.
4. **Configura e valida o sistema**:
   - Executa `--install-helper` (grupo `render`, serviço `kyty-lodhw.service`, `zswap`) e `--doctor`.
5. **Escolha da versão do emulador a manter** (quando há `pacman` no sistema, mas o pacote ainda não está instalado):
   - Pergunta se você deseja configurar o repositório `[bc250-emulators]` do MastaG em `/etc/pacman.conf`, instalar `kytyps5-native-git` via `pacman` e remover o AppImage, **ou** manter apenas o AppImage.
   - Com `-y` / `--yes`, a instalação via repositório do MastaG (`pacman`) é escolhida automaticamente como padrão.

## Parâmetros de Kernel aplicados

Por padrão, o toolkit garante os seguintes parâmetros:

- `ttm.pages_limit=3670016`
- `amdgpu.sched_policy=2`
- `amdgpu.vm_update_mode=0`
- `amdgpu.cwsr_enable=0`

Opcionalmente (via pergunta interativa ou flag `--eop`), também pode incluir:

- `amdgpu.bc250_gfx_eop_events=2` *(experimental — requer kernel `linux-cachyos-bc250`)*

## Opções de linha de comando

```text
Uso:
  instalar-kytyps5.sh [opções]

Opções:
  -h, --help            Exibe esta ajuda e sai
  -y, --yes             Modo não interativo (pula confirmações e usa padrões)
      --doctor          Baixa o AppImage temporário e roda apenas --doctor
      --install-helper  Baixa o AppImage temporário e roda apenas --install-helper
      --eop             Ativa amdgpu.bc250_gfx_eop_events=2 sem perguntar
      --no-eop          Não ativa amdgpu.bc250_gfx_eop_events=2 (padrão)
      --games-dir DIR   Define o diretório de jogos (padrão: ~/Games/PS5)
      --app-dir DIR     Define o diretório do AppImage (padrão: ~/Applications)
      --dry-run         Simula alterações persistentes (kernel/helper/pacman), baixa AppImage em /tmp para rodar --doctor e o remove ao final
```

### Exemplos (local e via `curl`)

> **Como passar opções usando `curl`:** sempre que quiser adicionar flags (como `--dry-run`, `--doctor`, `-y`, `--eop`), coloque `bash -s --` depois do `|` e liste as opções em seguida. Esse formato funciona em qualquer shell (`bash`, `fish`, `zsh`).

**Simular tudo antes de alterar o sistema (`--dry-run`):**

- Via `curl` (interativo):
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Cavalks/kytyps5-native-toolkit/main/instalar-kytyps5.sh | bash -s -- --dry-run
  ```
- Via `curl` (sem perguntas, usando respostas padrão):
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Cavalks/kytyps5-native-toolkit/main/instalar-kytyps5.sh | bash -s -- --dry-run -y
  ```
- Localmente (com parâmetro experimental da GPU):
  ```bash
  ./instalar-kytyps5.sh --dry-run --eop
  ```

**Verificar apenas a saúde da configuração (`--doctor`) sem instalar ou alterar nada:**

- Via `curl`:
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Cavalks/kytyps5-native-toolkit/main/instalar-kytyps5.sh | bash -s -- --doctor
  ```
- Localmente:
  ```bash
  ./instalar-kytyps5.sh --doctor
  ```

**Executar apenas a configuração dos serviços do sistema (`--install-helper`) usando AppImage temporário em `/tmp`:**

- Via `curl`:
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Cavalks/kytyps5-native-toolkit/main/instalar-kytyps5.sh | bash -s -- --install-helper
  ```
- Localmente:
  ```bash
  ./instalar-kytyps5.sh --install-helper
  ```

**Instalação não interativa mantendo parâmetros padrão:**

- Via `curl`:
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Cavalks/kytyps5-native-toolkit/main/instalar-kytyps5.sh | bash -s -- -y --no-eop
  ```
- Localmente:
  ```bash
  ./instalar-kytyps5.sh --yes --no-eop
  ```

## Testes locais

Para validar a sintaxe e a lógica de detecção de SO/bootloader e edição segura de arquivos de configuração (usando mocks em diretório temporário):

```bash
bash tests/test_instalar.sh
```

## Referências

- [MastaG/KytyPS5-Native](https://github.com/MastaG/KytyPS5-Native)
- [MastaG/bc250-emulators](https://github.com/MastaG/bc250-emulators)
