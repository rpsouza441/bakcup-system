# Backup System V3

Backup modular em Bash/systemd com estado estruturado, recuperação defensiva de
Docker, snapshot rsync, arquivo local verificado, envio direto e verificado a um
destino configurável via rclone, relatórios, watchdog e desligamento/despertar
controlado.

## Estado

As fases 1–5 implementam o pipeline de backup. A Fase 6 adiciona instalação
versionada, rollback/desinstalação não destrutivos e `power-cycle` protegido por
lock. Código concluído não equivale a implantação: o servidor de produção só
será alterado depois de uma conversa e janela aprovadas, e a V3 só será
considerada finalizada após sete ciclos reais validados.

## Comandos principais

- `bin/backup-run`: executa o pipeline completo.
- `bin/docker-recover`: restaura containers registrados após interrupção.
- `bin/backupctl`: aplica agenda, mostra status e reenvia relatórios.
- `bin/power-cycle`: `check`, `show`, `test` e o destrutivo `run` explícito.
- `bin/rclone-mount`: valida e executa mounts declarados em `RCLONE_MOUNTS`,
  sem assumir provedor.
- `install.sh`: instala release imutável, suporta `--dry-run` e `--rollback`.
- `uninstall.sh`: remove somente pontos de ativação V3 e preserva dados.

O layout instalado usa `/opt/backup-system/releases/<id>` e o link
`/opt/backup-system/current`. Configuração fica fora das releases em
`/etc/backup-system`; estado e logs ficam em `/var/lib/backup-system` e
`/var/log/backup-system`.

## Segurança operacional

O instalador não habilita nem inicia timers. O serviço de backup não pode ser
habilitado diretamente no boot. O `power-cycle` usa o mesmo `flock` do backup,
recusa estado pendente de recuperação Docker e só chega ao modo RTC `off` pelo
comando explícito `run`.

Mounts rclone são opcionais e independentes do upload do backup. Cada entrada
usa `NAME|REMOTE_PATH|LOCAL_PATH|MODE`, por exemplo
`fotos|gdrive:Pictures/Fotos|/FOTOS|readonly`. O instalador coloca a unit
genérica `rclone-mount@.service`, mas cada instância só é ativada por decisão do
operador.

Consulte o [guia de implantação](docs/deployment.md) e o
[guia de recuperação/rollback](docs/recovery.md) antes de testar em um host.

## Validação

Em Linux com as dependências instaladas:

```bash
bats tests/
shellcheck bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh
sudo tests/real-phase6-check.sh
```

O último comando é seguro por padrão; o teste real de desligar/despertar exige
flag e confirmação adicionais documentadas no guia de implantação.
