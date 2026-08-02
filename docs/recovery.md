<!-- generated-by: gsd-doc-writer -->
# Recuperação, rollback e desinstalação

Priorize nesta ordem: restaurar serviços Docker, impedir uma nova execução,
preservar evidências e somente então trocar código ou agenda.

## Interromper a automação

```bash
sudo systemctl disable --now backup.timer power-cycle.timer
sudo systemctl stop backup.service
sudo systemctl status backup.service --no-pager
```

Parar `backup.service` aciona `ExecStopPost`, que tenta recuperar Docker. Não
apague `/run/backup-system/docker-running.list` manualmente.

## Recuperar Docker

```bash
sudo ls -l /run/backup-system/docker-running.list
sudo /opt/backup-system/current/bin/docker-recover \
  --state /run/backup-system/docker-running.list
sudo docker ps
```

O comando é seguro quando não existe estado pendente e pode ser repetido. Ele
inicia apenas os containers capturados como ativos antes da parada. Se algum
container falhar, investigue-o individualmente; não use um comando que inicia
todos os containers parados do host.

## Encontrar a causa

```bash
sudo /opt/backup-system/current/bin/backupctl status
sudo jq . /var/lib/backup-system/latest/result.json
sudo tail -n 200 /var/log/backup-system/backup-service.log
sudo systemctl show backup.service \
  -p ActiveState -p SubState -p Result -p ExecMainStatus
```

Os logs detalhados ficam em `/var/log/backup-system/runs/<run-id>/`. Preserve o
`result.json`, o log do orquestrador e o log do módulo que falhou antes de
executar outro ciclo.

## Relatório não recebido

O backup pode estar correto mesmo que o SMTP tenha falhado. Verifique o estado
e o spool:

```bash
sudo /opt/backup-system/current/bin/backupctl status
sudo find /var/lib/backup-system/spool -maxdepth 1 -type f -name '*.mail' -ls
sudo /opt/backup-system/current/bin/backupctl flush-spool
sudo systemctl status backup-mail-retry.timer --no-pager
```

Não confunda ausência de email com sucesso. O watchdog alerta quando não houve
ciclo recente ou uma execução ficou presa.

## Upload interrompido

Um objeto em `RCLONE_PARTIAL_DIR` não é um backup válido. Preserve o TAR local,
confira espaço e conectividade e só repita o ciclo depois de assegurar que não
há processo ativo. A retenção remove parciais antigos separadamente; não mova
um parcial manualmente ao nome final sem validar tamanho e hash.

## Restaurar arquivos de dados

Escolha a fonte conforme o problema:

- `DATA_DEST/Atual` é o espelho navegável mais recente;
- `DATA_DEST/AAAA-MM-DD` contém arquivos substituídos ou removidos do espelho
  naquela data, não um snapshot completo independente;
- `ARCHIVE_DIR/backup_<host>_<data>.tar.gz` é uma cópia completa comprimida do
  espelho no momento daquele ciclo;
- o remote rclone guarda o arquivo completo e seu manifesto.

Nunca extraia diretamente sobre `DATA_SOURCE` na primeira tentativa. Restaure
para um diretório vazio, inspecione e depois copie somente o necessário:

```bash
sudo install -d -m 700 /mnt/restore-test
sudo tar -tf /caminho/backup_host_data.tar.gz >/dev/null
sudo tar -xzf /caminho/backup_host_data.tar.gz -C /mnt/restore-test
```

Para `tar.zst`, use `tar --zstd -xf ARQUIVO -C /mnt/restore-test`. Antes da
extração, compare o SHA-256 com o manifesto:

```bash
sha256sum /caminho/backup_host_data.tar.gz
jq . /caminho/backup_host_data.tar.gz.manifest.json
```

Se a cópia local não estiver disponível, baixe arquivo e manifesto do remote
sem alterar o original:

```bash
rclone copyto meu-remote:Backup-System-V3/ARQUIVO.tar.gz /mnt/restore/ARQUIVO.tar.gz
rclone copyto meu-remote:Backup-System-V3/ARQUIVO.tar.gz.manifest.json \
  /mnt/restore/ARQUIVO.tar.gz.manifest.json
```

Pare a aplicação relacionada antes de devolver bancos ou arquivos que ela
mantém abertos. Faça um teste funcional e preserve a fonte do restore até
confirmar que o serviço voltou corretamente.

## Rollback para uma release V3

Liste as releases e identifique a atual:

```bash
readlink -f /opt/backup-system/current
cat /opt/backup-system/current/VERSION
ls -1 /opt/backup-system/releases
```

Use o `install.sh` de uma cópia confiável do repositório:

```bash
sudo ./install.sh --dry-run --rollback RELEASE_ID
sudo ./install.sh --rollback RELEASE_ID
readlink -f /opt/backup-system/current
cat /opt/backup-system/current/VERSION
```

O rollback valida a release, reinstala suas units e troca `current`; não ativa
timers nem substitui `/etc/backup-system`. Valide as units, faça um ciclo manual
e só então reative a agenda aprovada.

## Retorno para V2

O retorno à V2 é um novo corte operacional, não uma função automática. Confirme
que todos os timers V3 estão desabilitados, restaure código/config/units a
partir da cópia anterior e verifique os caminhos efetivos com `systemctl cat`.
Nunca deixe V2 e V3 agendados ao mesmo tempo.

## Desinstalação não destrutiva

```bash
sudo ./uninstall.sh --dry-run
sudo ./uninstall.sh
```

A desinstalação remove somente units V3 permitidas e o link `current`. Ela
preserva releases, configuração, credenciais, histórico, logs, snapshots,
arquivos locais e objetos remotos. Exclusão desses dados é uma decisão separada
e deliberada.

## Verificação após recuperação

- Docker corresponde ao estado esperado e não há captura pendente;
- `backup.service` está inativo;
- somente os timers pretendidos estão ativos;
- `current/VERSION` identifica a release escolhida;
- configuração e credenciais permanecem com permissões restritas;
- um ciclo manual produz snapshot, TAR, remote e relatório válidos.
