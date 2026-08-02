<!-- generated-by: gsd-doc-writer -->
# Referência de configuração

A configuração instalada vive fora das releases:

- `/etc/backup-system/backup.conf`: dados, discos, rclone e agenda;
- `/etc/backup-system/report.conf`: email, spool, watchdog e relatórios;
- `/etc/backup-system/EXCLUDE`: padrões do rsync;
- `/etc/msmtprc`: credenciais e transporte SMTP;
- `/root/.config/rclone/rclone.conf`: credenciais e remotes do rclone.

Use `config/backup.conf.example`, `config/report.conf.example` e
`config/msmtprc.example` como modelos. Os arquivos `.conf` são scripts Bash:
preserve aspas, parênteses de arrays e não coloque espaços ao redor de `=`.

## Caminhos e storages

| Variável | Função |
|---|---|
| `DATA_SOURCE` | árvore de dados que será copiada |
| `DATA_DEST` | raiz do espelho `Atual` e dos incrementais datados |
| `ARCHIVE_DIR` | diretório dos TARs; vazio usa `DATA_DEST` |
| `LOG_DIR` | logs, normalmente `/var/log/backup-system` |
| `STORAGES` | array de discos físicos a verificar e montar |

Cada entrada de `STORAGES` usa `UUID:PONTO_MONTAGEM:LABEL:CRITICO`:

```bash
STORAGES=(
    "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee:/storage1:arquivo:0"
    "11111111-2222-3333-4444-555555555555:/storage2:backup:1"
)
```

O módulo procura o UUID, executa a verificação aplicável antes de montar um
filesystem desmontado e monta o dispositivo. Um storage não crítico pode gerar
`WARNING`; a falha do disco que contém `DATA_DEST` bloqueia o snapshot mesmo
que a entrada tenha `0`.

## Snapshot, arquivo e espaço

| Variável | Padrão | Observação |
|---|---:|---|
| `RSYNC_EXCLUDE_FILE` | `/etc/backup-system/EXCLUDE` | precisa existir quando configurado |
| `MIN_FREE_GB` | `50` | piso livre em `DATA_DEST` e `ARCHIVE_DIR` |
| `CLEANUP_MIN_KEEP_DAILY` | `2` | mínimo de incrementais datados preservados |
| `ARCHIVE_FORMAT` | `tar.gz` | também aceita `tar.zst`, que exige `zstd` |
| `DAILY_BACKUP_RETENTION` | `5` dias | retenção dos incrementais do rsync |
| `TAR_RETENTION_DAYS_LOCAL` | `4` dias | último TAR válido nunca é removido |
| `LOG_RETENTION_DAYS` | `30` dias | retenção de logs de execução |

O espelho atual fica em `DATA_DEST/Atual`. Arquivos substituídos ou removidos
do espelho são movidos pelo rsync para `DATA_DEST/AAAA-MM-DD`.

## Docker

| Variável | Padrão | Função |
|---|---:|---|
| `DOCKER_STOP_TIMEOUT` | `10` s | espera graciosa antes de escalar a parada |
| `DOCKER_START_SETTLE_SECONDS` | `10` s | espera antes de confirmar `running` |
| `DOCKER_RESTORE_ATTEMPTS` | `3` | tentativas por container |
| `DOCKER_RESTORE_BACKOFF` | `5 15 30` | intervalos entre tentativas |

O sistema captura somente containers ativos. Não use comandos genéricos como
`docker start $(docker ps -aq -f status=exited)` durante o backup: eles também
iniciam containers que já estavam parados antes.

## Upload rclone

| Variável | Padrão | Função |
|---|---:|---|
| `RCLONE_REMOTE` | vazio | remote incluindo `:`, como `gdrive:` ou `s3:` |
| `RCLONE_PATH` | `SERVER-BACKUP` | pasta dentro do remote |
| `RCLONE_CONFIG_FILE` | `/root/.config/rclone/rclone.conf` | credenciais externas ao Git |
| `RCLONE_PARTIAL_DIR` | `.partial` | staging de uploads incompletos |
| `UPLOAD_MAX_SECONDS` | `14400` | teto de 4 horas para upload travado |
| `RCLONE_DEEP_VERIFY` | `0` | relê todo o arquivo local quando vale `1` |
| `TAR_RETENTION_DAYS_REMOTE` | `7` dias | preserva sempre o último válido |
| `PARTIAL_MAX_AGE_HOURS` | `24` h | idade para limpar staging abandonado |

O remote é independente do provedor. O fluxo envia para `.partial`, compara
tamanho e hash quando o backend fornece checksum, promove ao nome final e envia
o manifesto. `RCLONE_DEEP_VERIFY=1` custa uma leitura local completa adicional.

## Mounts rclone opcionais

`RCLONE_MOUNTS` não é necessário para o backup remoto. Ele existe para
aplicações que precisam enxergar um remote como filesystem:

```bash
RCLONE_MOUNTS=(
    "documentos|gdrive:Documentos|/mnt/documentos|readonly"
)
```

Modos aceitos: `writes`, `readonly` e `full`. O nome identifica a unit
`rclone-mount@NOME.service`. Valide antes de habilitar:

```bash
sudo /opt/backup-system/current/bin/rclone-mount list
sudo /opt/backup-system/current/bin/rclone-mount check documentos
sudo systemctl enable --now rclone-mount@documentos.service
```

## Email, severidade e watchdog

| Variável | Padrão | Função |
|---|---:|---|
| `EMAIL` | sem padrão útil | destinatário do relatório |
| `EMAIL_FROM` | `backup@localhost` | cabeçalho From |
| `REPORT_ACKNOWLEDGED_CODES` | vazio | reduz apenas a severidade do assunto |
| `SPOOL_DIR` | `/var/lib/backup-system/spool` | mensagens não entregues |
| `SPOOL_RETRY_MAX_AGE_HOURS` | `24` h | limite para reenvio |
| `WATCHDOG_MAX_AGE_HOURS` | `26` h | alerta por ausência de ciclo recente |
| `WATCHDOG_STALE_RUN_HOURS` | `8` h | alerta por execução presa |
| `REPORT_RETENTION_DAYS` | `30` dias | relatórios textuais locais |

Deixe `REPORT_ACKNOWLEDGED_CODES=""` para que alertas SMART e de filesystem
continuem elevando o assunto. Ao reconhecer um código, o achado continua no
corpo do email; apenas o assunto é rebaixado quando todos os códigos daquele
módulo foram reconhecidos.

## Agenda e power cycle

```bash
BACKUP_ON_CALENDAR="*-*-* 06:30:00"
POWER_CYCLE_WAKE_SECONDS=18000
```

`BACKUP_ON_CALENDAR` aceita expressões do calendário systemd. Aplique-a com
`backupctl apply-config`; não edite a unit manualmente. O timer de backup usa
`Persistent=false`, então não inicia um backup atrasado durante o expediente.
O watchdog cobre ciclos perdidos.

`POWER_CYCLE_WAKE_SECONDS` é o intervalo entre o desligamento e o despertar
RTC, aceito entre 300 e 86400 segundos. O horário de desligamento pertence a
`power-cycle.timer` e deve ser revisado separadamente.

## Verificações e limites operacionais

| Variável | Padrão | Função |
|---|---:|---|
| `UUID_CHECK_ATTEMPTS` | `6` | tentativas para localizar cada UUID |
| `UUID_CHECK_INTERVAL` | `10` s | intervalo entre tentativas |
| `NTP_WAIT_SECONDS` | `120` s | espera limitada pela sincronização do relógio |
| `SMART_TEMP_WARN` | `55` °C | temperatura que gera alerta SMART |
| `RSYNC_MAX_ISSUE_FILES` | `50` | máximo de erros de arquivo detalhados no estado |

`RCLONE_HEALTH_TIMEOUT`, `TAR_COPY_TIMEOUT` e `TAR_COPY_RETRIES` permanecem no
exemplo por compatibilidade com scripts legados em `services/`; o pipeline V3
usa upload direto e `UPLOAD_MAX_SECONDS`.

## Validação segura

```bash
sudo bash -n /etc/backup-system/backup.conf
sudo bash -n /etc/backup-system/report.conf
sudo systemd-analyze calendar '*-*-* 06:30:00'

sudo bash -c '
source /etc/backup-system/backup.conf
declare -p STORAGES RCLONE_MOUNTS
printf "source=%s\ndest=%s\narchive=%s\nremote=%s%s\n" \
  "$DATA_SOURCE" "$DATA_DEST" "$ARCHIVE_DIR" "$RCLONE_REMOTE" "$RCLONE_PATH"
'
```

Proteja os arquivos do operador com modo `600` e nunca os adicione ao Git.
