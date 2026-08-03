<!-- generated-by: gsd-doc-writer -->
# Backup System V3

Sistema de backup para servidores Linux, construído em Bash e systemd. Ele cria
um snapshot local com rsync, gera um arquivo comprimido verificado, envia esse
arquivo para qualquer destino configurado no rclone e entrega um relatório por
email. Durante o snapshot, pode parar os containers Docker e garante que apenas
os containers que estavam ativos sejam restaurados, inclusive após falhas ou
interrupções.

O projeto foi pensado para servidores domésticos e pequenos servidores em que
segurança operacional importa tanto quanto copiar os arquivos: cada execução
possui estado estruturado, logs por módulo, checksums dos artefatos e caminhos
de instalação e rollback previsíveis.

## O que ele faz

- valida configuração e comandos antes de qualquer operação de disco;
- localiza e monta storages físicos por UUID, mesmo sem entradas no
  `/etc/fstab`, e registra alertas de filesystem;
- confirma os destinos somente depois da montagem e bloqueia qualquer fallback
  silencioso para o filesystem raiz;
- mantém um espelho em `DATA_DEST/Atual` e versões incrementais datadas;
- reduz a indisponibilidade: Docker fica parado somente durante o rsync;
- cria um `tar.gz` ou `tar.zst`, valida o TAR e grava tamanho e SHA-256;
- envia diretamente com `rclone copyto`, valida o objeto remoto e só então o
  promove de `.partial` para o nome definitivo;
- aplica retenção local e remota sem apagar o último backup válido;
- envia relatório por email e guarda falhas SMTP em um spool para reenvio;
- agenda backup, watchdog e reenvio com timers do systemd;
- oferece desligamento com despertar RTC opcional e protegido.

## Comece por aqui

1. Leia o [guia de início](docs/GETTING-STARTED.md) para instalar, configurar e
   executar o primeiro backup manual.
2. Use a [referência de configuração](docs/CONFIGURATION.md) para adaptar
   discos, caminhos, retenção, rclone, email e horários.
3. Antes de ativar timers ou substituir uma instalação anterior, siga o
   [guia de implantação](docs/deployment.md).
4. Guarde o [guia de restauração, recuperação e rollback](docs/recovery.md)
   acessível fora do servidor.

O [índice da documentação](docs/README.md) reúne os guias por objetivo.

## Visão rápida do fluxo

```text
preflight básico → storage → validar destinos → SMART/limpeza → parar Docker
                                                              ↓
email ← retenção ← rclone ← arquivo verificado ← restaurar Docker ← rsync
```

Os discos físicos podem começar desmontados após o boot. `storage` resolve cada
entrada de `STORAGES` pelo UUID, executa `fsck.ext4` somente quando o dispositivo
não está montado, monta e verifica o mountpoint. Só então o pipeline aceita
`DATA_DEST`. Se o disco não aparecer, o snapshot não começa e nada é gravado na
raiz.

SMART é informativo: os alertas aparecem no relatório, mas não transformam um
backup utilizável em falha. O estado final separa quatro dimensões: backup
local, arquivo, nuvem e Docker.

## Instalação resumida

Em um host Linux com systemd:

```bash
git clone <URL_DO_REPOSITORIO> backup-system-v3
cd backup-system-v3

sudo ./install.sh --dry-run --release-id v3-inicial
sudo ./install.sh --release-id v3-inicial
sudoedit /etc/backup-system/backup.conf
sudoedit /etc/backup-system/report.conf
sudoedit /etc/backup-system/EXCLUDE

sudo /opt/backup-system/current/bin/backupctl apply-config
sudo systemctl start backup.service
sudo /opt/backup-system/current/bin/backupctl status
```

O instalador cria uma release imutável em
`/opt/backup-system/releases/<id>`, selecionada pelo link
`/opt/backup-system/current`. As configurações ficam em
`/etc/backup-system`, o estado em `/var/lib/backup-system` e os logs em
`/var/log/backup-system`.

O instalador **não habilita nem inicia timers**. Só habilite a automação depois
de validar um ciclo manual completo. Veja todos os pré-requisitos, inclusive a
criação do arquivo `EXCLUDE`, no [guia de início](docs/GETTING-STARTED.md).

## Comandos do operador

| Comando | Finalidade |
|---|---|
| `systemctl start backup.service` | Executa um backup manual pela unit instalada |
| `backupctl status` | Resume a execução mais recente a partir de `result.json` |
| `backupctl apply-config` | Valida e aplica `BACKUP_ON_CALENDAR` |
| `backupctl flush-spool` | Tenta reenviar relatórios pendentes |
| `docker-recover --state ARQUIVO` | Restaura a captura Docker pendente |
| `rclone-mount list` | Lista mounts opcionais declarados na configuração |
| `power-cycle check|show|test` | Verifica RTC sem desligar o servidor |

Use os executáveis pelo caminho `/opt/backup-system/current/bin/` quando eles
não estiverem no `PATH`.

## Garantias e limites importantes

- O backup remoto usa um remote já criado com `rclone config`; credenciais não
  pertencem ao repositório.
- Mounts rclone são opcionais e independentes do upload do backup.
- `power-cycle run` desliga o host. O timer correspondente vem desativado e só
  deve ser habilitado após o teste progressivo documentado.
- O sistema não substitui testes periódicos de restauração nem corrige discos
  com falhas SMART.
- Nunca mantenha V2 e V3 agendados ao mesmo tempo.

## Desenvolvimento

Os testes automatizados usam Bats e a análise estática usa ShellCheck:

```bash
bats tests/
shellcheck bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh
```

Consulte [desenvolvimento](docs/DEVELOPMENT.md),
[testes](docs/TESTING.md) e [arquitetura](docs/ARCHITECTURE.md) para detalhes.
