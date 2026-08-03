<!-- generated-by: gsd-doc-writer -->
# Implantação segura

Este guia cobre uma instalação nova, a substituição de uma versão anterior e a
ativação gradual das automações. O instalador coloca arquivos no host, mas não
habilita nem inicia timers.

## Layout instalado

```text
/opt/backup-system/releases/<release-id>/   código imutável
/opt/backup-system/current                  link para a release ativa
/etc/backup-system/                         configuração preservada
/var/lib/backup-system/                     estado, execuções e spool
/var/log/backup-system/                     logs e relatórios
```

Cada release contém `VERSION` com `release_id`, commit Git e data de instalação.

## Checklist antes da mudança

1. Escolha uma janela em que containers possam ficar indisponíveis durante o
   rsync inicial.
2. Confirme espaço em `DATA_DEST`, `ARCHIVE_DIR` e no remote.
3. Registre `git rev-parse HEAD` e o estado atual de services, timers, crontab e
   containers.
4. Copie a configuração e a implementação anterior para armazenamento
   protegido, incluindo rclone e msmtp.
5. Confirme que existe um caminho de acesso ao host caso rede, Docker ou RTC
   não volte.
6. Não prossiga se `backup.service` estiver ativo ou se houver recuperação
   Docker pendente.

Exemplo de inventário, ajustando os caminhos ao host:

```bash
sudo systemctl list-timers --all > timers-before.txt
sudo systemctl list-unit-files 'backup*' > units-before.txt
sudo docker ps --format '{{.Names}}' | sort > docker-before.txt
sudo cp -a /etc/backup-system backup-system-config-before
```

Guarde esses arquivos fora do diretório que será substituído e proteja cópias
com credenciais.

## Instalação nova

```bash
RELEASE_ID="v3-$(date +%Y%m%d-%H%M%S)-$(git rev-parse --short=12 HEAD)"
sudo ./install.sh --dry-run --release-id "$RELEASE_ID"
sudo ./install.sh --release-id "$RELEASE_ID"
```

Configure `/etc/backup-system` seguindo
[GETTING-STARTED.md](GETTING-STARTED.md). Depois confira:

```bash
readlink -f /opt/backup-system/current
cat /opt/backup-system/current/VERSION
systemctl is-active backup.service || true
systemctl list-timers --all | grep -E 'backup|power-cycle' || true
```

## Atualizando uma V3 existente

O instalador cria outra release e troca apenas o symlink `current`. Ele não
substitui arquivos já existentes em `/etc/backup-system` e mantém estado e logs
fora da release. Registre a release anterior antes da troca:

```bash
cd /root/backup-system-v3
git pull --ff-only origin main

OLD_RELEASE="$(basename "$(readlink -f /opt/backup-system/current)")"
RELEASE_ID="v3-storage-order-$(date +%Y%m%d-%H%M%S)-$(git rev-parse --short=12 HEAD)"
printf 'anterior=%s\nnova=%s\n' "$OLD_RELEASE" "$RELEASE_ID"

systemctl is-active --quiet backup.service && {
  echo "backup em execução; não instalar agora"
  exit 1
}

sudo ./install.sh --dry-run --release-id "$RELEASE_ID"
sudo ./install.sh --release-id "$RELEASE_ID"
```

O instalador valida as units, executa `systemctl daemon-reload` e não habilita
timers novos. Confirme que a configuração foi preservada e teste a ordem sem
montar os discos manualmente:

```bash
sudo bash -n /etc/backup-system/backup.conf
readlink -f /opt/backup-system/current
cat /opt/backup-system/current/VERSION

sudo findmnt /storage0 /storage1 /storage2 /storage3 || true
sudo systemctl start --no-block backup.service
watch -n 5 sudo /opt/backup-system/current/bin/backupctl status
```

Ao final:

```bash
sudo findmnt /storage1 /storage2
df -hT /storage1 /storage2
sudo /opt/backup-system/current/bin/backupctl status
test "$(findmnt -nro TARGET -T /storage2/backup-system-v3)" = /storage2
```

Para um teste controlado de storage ausente, mantenha timers desativados e não
desmonte um filesystem em uso. Após confirmar que o UUID realmente não está
disponível, a execução deve falhar antes de `docker-stop`; verifique que não foi
criado snapshot na raiz subjacente:

```bash
mountpoint -q /storage2 || test ! -e /storage2/backup-system-v3/Atual
```

### Rollback da release

Pare novas execuções, restaure qualquer captura Docker pendente e selecione a
release registrada em `OLD_RELEASE`:

```bash
sudo systemctl disable --now backup.timer power-cycle.timer
sudo systemctl stop backup.service || true

if sudo test -s /run/backup-system/docker-running.list; then
  sudo /opt/backup-system/current/bin/docker-recover \
    --state /run/backup-system/docker-running.list
fi

sudo ./install.sh --dry-run --rollback "$OLD_RELEASE"
sudo ./install.sh --rollback "$OLD_RELEASE"
readlink -f /opt/backup-system/current
sudo /opt/backup-system/current/bin/backupctl status
```

Somente reative `backup.timer` depois de validar a release anterior. O rollback
troca código e units; não apaga `/etc/backup-system`, `/var/lib/backup-system`,
`/var/log/backup-system` nem artefatos de backup.

## Substituindo uma V2

Não execute os dois agendadores. Preserve primeiro o código, configuração,
units e agenda da V2. Faça o dry-run com a opção que autoriza explicitamente a
aposentadoria:

```bash
sudo ./install.sh --dry-run --release-id "$RELEASE_ID" --retire-v2
sudo ./install.sh --release-id "$RELEASE_ID" --retire-v2
```

`--retire-v2` desabilita `backup.timer` e `backup.service` legados antes de
instalar as units V3. Ele não remove os dados da V2 e não ativa a agenda V3.
Não use essa opção sem saber onde está a cópia recuperável da instalação
anterior.

## Ciclo manual de aceitação

Mantenha todos os timers V3 desativados. Valide config, storage, rclone e email;
depois execute exatamente um ciclo:

```bash
sudo systemctl start backup.service
sudo /opt/backup-system/current/bin/backupctl status
```

Compare os containers ativos antes/depois e valide os artefatos conforme
[TESTING.md](TESTING.md). Uma falha exige diagnóstico e, se aplicável,
recuperação Docker antes de qualquer nova tentativa.

## Ativação gradual

Edite `BACKUP_ON_CALENDAR`, aplique o drop-in e valide o próximo horário:

```bash
sudo /opt/backup-system/current/bin/backupctl apply-config
sudo systemctl enable --now backup.timer
sudo systemctl enable --now backup-watchdog.timer backup-mail-retry.timer
systemctl list-timers --all | grep -E 'backup|power-cycle'
```

O antigo `backup-report.timer` deve permanecer desativado: o email já integra o
pipeline. `backup.service` é estático e deve ficar inativo entre execuções.

## Power cycle opcional

O timer de exemplo executa o desligamento às 01:00. O intervalo padrão de
`POWER_CYCLE_WAKE_SECONDS=18000` programa despertar cinco horas depois, por
volta de 06:00; um backup às 06:30 deixa margem para boot, rede, discos e NTP.

Teste nesta ordem:

```bash
sudo /opt/backup-system/current/bin/power-cycle check
sudo /opt/backup-system/current/bin/power-cycle show
sudo /opt/backup-system/current/bin/power-cycle test --seconds 300
sudo /opt/backup-system/current/bin/power-cycle show
```

`test` usa o modo RTC `no` e não desliga. Somente depois de comprovar em uma
janela controlada que `power-cycle run --seconds 300` desliga e desperta o host,
habilite:

```bash
sudo systemctl enable --now power-cycle.timer
systemctl list-timers --all | grep power-cycle
```

O comando destrutivo recusa execução se o lock de backup estiver ocupado ou se
existir uma captura Docker pendente. Firmware sem suporte a despertar de S5
pode desligar sem voltar; mantenha acesso alternativo durante o teste.

## Sete ciclos automáticos

Considere a implantação aceita somente após sete ciclos consecutivos com
evidência completa:

| Ciclo | Wake/horário | Resultado | Docker | TAR local | Remote rclone | Email | Responsável |
|---:|---|---|---|---|---|---|---|
| 1 | | | | | | | |
| 2 | | | | | | | |
| 3 | | | | | | | |
| 4 | | | | | | | |
| 5 | | | | | | | |
| 6 | | | | | | | |
| 7 | | | | | | | |

Falha de recuperação Docker, artefato ausente/corrompido, upload não verificado,
relatório perdido, timer inesperado ou host que não desperta são gatilhos para
interromper a automação e seguir [recovery.md](recovery.md).
