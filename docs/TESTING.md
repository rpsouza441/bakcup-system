<!-- generated-by: gsd-doc-writer -->
# Testes

O projeto combina testes Bats isolados, análise estática e verificações reais
opt-in. Rode primeiro a suíte que usa fixtures; ela não deve tocar nos dados ou
containers do host.

## Suíte automatizada

```bash
bats tests/
```

Os testes cobrem runner e estado, dependências e finalizadores, ciclo Docker,
rsync, storage, SMART, arquivo, upload e retenção rclone, relatório, watchdog,
agenda, instalação, rollback, desinstalação, power cycle e units systemd.

Para executar apenas uma área:

```bash
bats tests/docker-recover.bats tests/docker-lifecycle.bats
bats tests/cloud-upload.bats tests/retention.bats
bats tests/report.bats tests/report-flow.bats
bats tests/install.bats tests/systemd-units.bats
```

## Sintaxe e análise estática

```bash
bash -n bin/* lib/*.sh modules/*.sh install.sh uninstall.sh
shellcheck bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh
```

## Verificações reais

Leia o script antes de executá-lo. Estes testes exigem Linux e podem precisar
de root:

| Comando | Escopo e risco |
|---|---|
| `sudo bash tests/real-docker-check.sh` | cria três containers descartáveis e testa captura/restauração somente deles |
| `sudo bash tests/real-docker-fullhost.sh --yes-stop-everything` | para e restaura todos os containers ativos do host; use só em janela aprovada |
| `sudo bash tests/real-phase6-check.sh` | testa install/dry-run/rollback em diretórios temporários e RTC sem desligar |

`tests/real-phase6-check.sh --rtcwake-off-test` pode desligar fisicamente o
host e ainda exige a confirmação exata solicitada pelo script. Esse teste não
faz parte da validação padrão.

## Validação de uma instalação

Depois de instalar e antes de ativar timers:

```bash
sudo systemd-analyze verify \
  /etc/systemd/system/backup.service \
  /etc/systemd/system/backup.timer \
  /etc/systemd/system/backup-watchdog.service \
  /etc/systemd/system/backup-watchdog.timer \
  /etc/systemd/system/backup-mail-retry.service \
  /etc/systemd/system/backup-mail-retry.timer \
  /etc/systemd/system/power-cycle.service \
  /etc/systemd/system/power-cycle.timer

sudo systemctl start backup.service
sudo /opt/backup-system/current/bin/backupctl status
```

Um ciclo de aceitação deve verificar, além do status:

- igualdade exata entre containers ativos antes e depois;
- ausência de captura em `/run/backup-system/docker-running.list`;
- integridade, tamanho e SHA-256 do TAR local;
- tamanho/hash do objeto remoto e presença do manifesto;
- ausência de objeto `.partial` abandonado;
- entrega do email ou presença controlada no spool;
- visibilidade dos alertas SMART.

Para implantação definitiva, registre sete ciclos automáticos consecutivos.
O modelo de evidências está em [deployment.md](deployment.md).

## Diagnóstico de falha

Comece pelo estado estruturado e depois abra os logs apontados nele:

```bash
sudo /opt/backup-system/current/bin/backupctl status
sudo jq . /var/lib/backup-system/latest/result.json
sudo tail -n 100 /var/log/backup-system/runs/$(basename \
  "$(readlink -f /var/lib/backup-system/latest)")/orchestrator.log
```

Se Docker estiver envolvido, trate a recuperação antes de repetir o teste. Não
inicie um segundo backup enquanto `backup.service` estiver ativo.
