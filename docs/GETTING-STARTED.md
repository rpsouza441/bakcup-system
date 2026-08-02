<!-- generated-by: gsd-doc-writer -->
# Primeiros passos

Este guia leva uma instalação nova até o primeiro ciclo manual validado. Não
habilite timers antes de chegar à última seção.

## 1. Pré-requisitos

Use Linux com systemd e acesso root. O pipeline exige Bash, `jq`, `rsync`,
`flock`, `df`, `mountpoint`, `blkid`, `mount` e `date`. Para todos os recursos,
instale também rclone, msmtp, smartmontools, utilitários ext4 e Docker.

Em Debian/Ubuntu, uma base típica é:

```bash
sudo apt update
sudo apt install bash jq rsync rclone msmtp smartmontools util-linux e2fsprogs tar gzip
```

Docker é opcional. Sem ele, o backup de arquivos funciona, mas não há
containers para parar e restaurar. Bats e ShellCheck são necessários apenas
para desenvolvimento e testes.

## 2. Obtenha o código e faça o dry-run

```bash
git clone <URL_DO_REPOSITORIO> backup-system-v3
cd backup-system-v3
git rev-parse HEAD

sudo ./install.sh --dry-run --release-id v3-inicial
```

Revise a saída. O dry-run não escreve a release nem ativa serviços. Em um host
que já possui uma V2 habilitada, pare aqui e siga
[deployment.md](deployment.md): a troca exige backup da configuração e a opção
explícita `--retire-v2`.

## 3. Instale sem ativar a agenda

```bash
sudo ./install.sh --release-id v3-inicial
readlink -f /opt/backup-system/current
cat /opt/backup-system/current/VERSION
```

O instalador copia os exemplos para `/etc/backup-system/backup.conf` e
`/etc/backup-system/report.conf` apenas se esses arquivos não existirem. Uma
configuração existente é preservada byte a byte. Nenhum timer é habilitado.

## 4. Configure os caminhos e discos

Edite:

```bash
sudoedit /etc/backup-system/backup.conf
```

No mínimo, defina:

```bash
DATA_SOURCE="/srv/dados"
DATA_DEST="/mnt/backup/snapshots"
ARCHIVE_DIR="/mnt/arquivo/backup-system-v3"

STORAGES=(
    "UUID-DO-DISCO-BACKUP:/mnt/backup:backup:1"
    "UUID-DO-DISCO-ARQUIVO:/mnt/arquivo:arquivo:0"
)
```

Descubra UUIDs com `sudo blkid`. O quarto campo de cada storage é `1` quando a
falha deve bloquear o backup e `0` quando deve gerar apenas aviso. O destino
que contém `DATA_DEST` é sempre tratado como crítico pelo módulo de storage.

Crie os diretórios somente depois de confirmar que os discos corretos estão
montados:

```bash
sudo install -d -m 700 /mnt/backup/snapshots
sudo install -d -m 700 /mnt/arquivo/backup-system-v3
df -h /mnt/backup/snapshots /mnt/arquivo/backup-system-v3
```

## 5. Crie as exclusões do rsync

O instalador não inventa exclusões. Crie o caminho definido por
`RSYNC_EXCLUDE_FILE`:

```bash
sudo touch /etc/backup-system/EXCLUDE
sudo chmod 600 /etc/backup-system/EXCLUDE
sudoedit /etc/backup-system/EXCLUDE
```

Um padrão por linha, usando a sintaxe do `--exclude-from` do rsync. Exemplo:

```text
cache/
*.tmp
lost+found/
```

## 6. Configure o destino rclone

Crie as credenciais fora do projeto:

```bash
sudo rclone config
sudo rclone lsd meu-remote: --max-depth 1
```

Depois informe apenas o remote e a pasta em `backup.conf`:

```bash
RCLONE_REMOTE="meu-remote:"
RCLONE_PATH="Backup-System-V3"
RCLONE_CONFIG_FILE="/root/.config/rclone/rclone.conf"
```

O backend pode ser Google Drive, OneDrive, S3 ou outro suportado pelo rclone.
Teste leitura e escrita com um arquivo descartável antes do primeiro backup.
Não configure `RCLONE_MOUNTS` apenas para enviar o backup: o upload é direto e
não depende de mount.

## 7. Configure o email

```bash
sudoedit /etc/backup-system/report.conf
sudoedit /etc/msmtprc
sudo chmod 600 /etc/backup-system/backup.conf \
  /etc/backup-system/report.conf /etc/backup-system/EXCLUDE /etc/msmtprc
```

Em `report.conf`, defina `EMAIL` e `EMAIL_FROM`. Use
`config/msmtprc.example` como referência para o msmtp, mas nunca copie senha ou
token para o Git. Teste o transporte separadamente:

```bash
printf 'Subject: teste msmtp\n\nfuncionando\n' | sudo msmtp destinatario@example.com
```

## 8. Valide a configuração

```bash
sudo bash -n /etc/backup-system/backup.conf
sudo bash -n /etc/backup-system/report.conf

sudo BACKUP_CONFIG=/etc/backup-system/backup.conf \
  /opt/backup-system/current/modules/preflight.sh
sudo BACKUP_CONFIG=/etc/backup-system/backup.conf \
  /opt/backup-system/current/modules/storage.sh
```

Confira também `df -h`, `mount`, `rclone lsd` e os UUIDs. Corrija qualquer
falha antes de prosseguir.

## 9. Execute um ciclo manual

Registre os containers ativos antes do teste e dispare a unit uma única vez:

```bash
docker ps --format '{{.Names}}' | sort > /tmp/docker-before.txt
sudo systemctl start backup.service
sudo /opt/backup-system/current/bin/backupctl status
sudo journalctl -u backup.service --since today
```

A unit é `oneshot`; o comando `systemctl start` aguarda o término. Para
acompanhar em outro terminal, consulte:

```bash
sudo tail -f /var/log/backup-system/backup-service.log
sudo /opt/backup-system/current/bin/backupctl status
```

Ao final, confirme:

- os quatro estados `backup`, `archive`, `cloud` e `docker` estão `SUCCESS`;
- os containers originalmente ativos voltaram e os originalmente parados não
  foram iniciados;
- o TAR local abre com `tar -tf` e seu tamanho/SHA-256 correspondem ao
  `result.json`;
- o objeto remoto final e o manifesto existem, sem `.partial` recente;
- o email chegou e não há relatórios pendentes no spool.

Alertas SMART devem continuar visíveis. Eles não invalidam sozinhos um backup
que foi produzido e verificado.

## 10. Aplique e ative a agenda

Defina `BACKUP_ON_CALENDAR` em `backup.conf`, aplique e confira:

```bash
sudo /opt/backup-system/current/bin/backupctl apply-config
systemd-analyze calendar '*-*-* 06:30:00'
sudo systemctl enable --now backup.timer
sudo systemctl enable --now backup-watchdog.timer backup-mail-retry.timer
systemctl list-timers --all | grep -E 'backup|power-cycle'
```

O desligamento automático é separado e opcional. Não habilite
`power-cycle.timer` como parte da instalação comum; siga o teste progressivo
em [deployment.md](deployment.md).
