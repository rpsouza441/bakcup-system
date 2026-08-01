# Sistema de Backup Modular

Sistema de backup automatizado com relatórios por email, em arquitetura modular com mounts OneDrive persistentes.

## Funcionalidades

- **Backup rsync incremental** com versionamento diário
- **Backup TAR comprimido** para OneDrive
- **Verificação SMART** dos discos
- **Relatórios por email** com status detalhado
- **Mounts OneDrive persistentes** via systemd + rclone
- **Gestão automática** de containers Docker durante backup

## Estrutura

```
/opt/backup-system/
├── backup-orchestrator.sh     # Orquestrador de backup
├── report-generator.sh        # Gerador de relatórios
├── config/
│   ├── backup.conf            # Config do backup (criar a partir do .example)
│   ├── backup.conf.example    # Exemplo de configuração
│   ├── report.conf            # Config do relatório (criar a partir do .example)
│   ├── report.conf.example    # Exemplo de configuração
│   └── msmtprc.example        # Exemplo config SMTP
├── lib/common.sh              # Funções compartilhadas
├── services/
│   ├── storage-mounts.sh      # Montagem de storages físicos
│   ├── docker-control.sh      # Controle de containers Docker
│   ├── smart-check.sh         # Verificação SMART dos discos
│   ├── rsync-backup.sh        # Backup rsync incremental
│   ├── tar-backup.sh          # Criação de TAR para OneDrive
│   ├── cleanup.sh             # Limpeza de backups antigos
│   └── report/                # Módulos do relatório
│       ├── analyze-backup.sh
│       ├── analyze-smart.sh
│       ├── analyze-rsync.sh
│       ├── analyze-disk.sh
│       └── send-email.sh
└── systemd/
    ├── backup.service
    ├── backup-report.service
    ├── backup-report.timer    # Agenda relatório às 09:00
    └── rclone-*.service       # Mounts OneDrive
```

## Configuração Inicial

### 1. Copiar arquivos para o servidor

```bash
sudo cp -r * /opt/backup-system/
sudo chmod +x /opt/backup-system/*.sh
sudo chmod +x /opt/backup-system/services/*.sh
sudo chmod +x /opt/backup-system/services/report/*.sh
```

### 2. Configurar arquivos de configuração

Os arquivos de configuração devem ser criados a partir dos exemplos:

```bash
cd /opt/backup-system/config

# Criar configuração de backup
cp backup.conf.example backup.conf

# Criar configuração de relatório
cp report.conf.example report.conf

# Editar com seus valores
nano backup.conf
nano report.conf
```

### 3. Configurações Obrigatórias

#### Arquivo: `config/backup.conf`

| Variável | Descrição | Exemplo |
|----------|-----------|---------|
| `DATA_SOURCE` | Diretório fonte dos dados | `/path/to/source` |
| `DATA_DEST` | Diretório destino do backup | `/path/to/backup` |
| `STORAGES` | Array de discos para montar | Ver formato abaixo |
| `ONEDRIVE_MOUNTS` | Array de mounts OneDrive | Ver formato abaixo |

**Formato STORAGES** (obter UUID com `sudo blkid`):
```bash
"UUID:MOUNT_POINT:LABEL:CRITICAL"
# Exemplo:
"xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx:/storageX:storageX:1"
```

**Formato ONEDRIVE_MOUNTS**:
```bash
"REMOTE_PATH:LOCAL_PATH:MODE"
# Exemplo:
"SERVER-BACKUP:/SERVER-BACKUP:writes"
```

#### Arquivo: `config/report.conf`

| Variável | Descrição | Exemplo |
|----------|-----------|---------|
| `EMAIL` | Email para receber relatórios | `admin@exemplo.com` |
| `WEBHOOK_URL` | URL de webhook (opcional) | `https://hooks.slack.com/...` |
| `SMART_ALERT_LEVEL` | Nível de alerta SMART | `INFO`, `WARNING`, `CRITICAL` |

### 4. Configurar envio de email (msmtp)

```bash
# Instalar msmtp
sudo apt install msmtp msmtp-mta

# Copiar configuração exemplo
sudo cp /opt/backup-system/config/msmtprc.example /etc/msmtprc
sudo chmod 600 /etc/msmtprc

# Editar com suas credenciais
sudo nano /etc/msmtprc
```

**Para criar uma App Password do Gmail:**
1. Acesse: https://myaccount.google.com/apppasswords
2. Em "Selecionar app", escolha "Mail"
3. Em "Selecionar dispositivo", escolha "Outro" e digite o nome do servidor
4. Copie a senha de 16 caracteres gerada (sem espaços)
5. Cole no campo `password` do arquivo `/etc/msmtprc`

**Testar envio:**
```bash
echo "Teste de email" | msmtp seu_email@gmail.com
```

### 5. Configurar rclone (OneDrive)

```bash
# Configurar rclone
rclone config

# Seguir o wizard para configurar o remote "onedrive"
# O nome do remote deve ser "onedrive"
```

### 6. Instalar services do systemd

```bash
sudo cp /opt/backup-system/systemd/*.service /etc/systemd/system/
sudo cp /opt/backup-system/systemd/*.timer /etc/systemd/system/
sudo systemctl daemon-reload

# OneDrive persistente
sudo systemctl enable --now rclone-onedrive@SERVER-BACKUP.service

# Backup no boot
sudo systemctl enable backup.service

# Relatório diário às 09:00
sudo systemctl enable --now backup-report.timer
```

## Uso

### Executar backup manualmente
```bash
sudo /opt/backup-system/backup-orchestrator.sh
```

### Gerar relatório manualmente
```bash
sudo /opt/backup-system/report-generator.sh
```

### Verificar status dos serviços
```bash
# Status do timer de relatório
systemctl status backup-report.timer

# Status dos mounts OneDrive
systemctl status rclone-onedrive@SERVER-BACKUP.service

# Últimos logs de backup
journalctl -u backup.service -n 50
```

## Logs

| Localização | Descrição |
|-------------|-----------|
| `/var/log/backup-system/backup_*.log` | Logs de execução do backup |
| `/var/log/backup-system/rsync_*.log` | Logs detalhados do rsync |
| `/var/log/backup-system/smart_latest.log` | Último relatório SMART |
| `/var/log/backup-system/reports/` | Relatórios gerados |
| `/var/log/backup-system/rclone-*.log` | Logs do rclone |

## Troubleshooting

### Backup não executa
```bash
# Verificar se há lock ativo
cat /var/run/backup.lock
# Se o processo não existir, remover o lock
sudo rm /var/run/backup.lock
```

### OneDrive não monta
```bash
# Verificar logs do rclone
journalctl -u rclone-onedrive@SERVER-BACKUP.service -n 50

# Testar manualmente
rclone lsd onedrive:SERVER-BACKUP
```

### Email não envia
```bash
# Testar msmtp
echo "Teste" | msmtp -v seu_email@gmail.com

# Verificar log
cat /var/log/msmtp.log
```

## Backup System V3 (em desenvolvimento)

Uma nova versão do sistema (runner com estado estruturado, dependências entre módulos,
finalizers obrigatórios e recuperação garantida do Docker) está sendo construída em paralelo,
sem alterar o fluxo V2 documentado acima. Ver `.planning/PROJECT.md` e `.planning/ROADMAP.md`
para o plano completo.

Arquivos da V3 (Fases 1 a 3 - runner, segurança do Docker e backup local):

```
bin/backup-run       # ponto de entrada V3
bin/docker-recover   # recuperação idempotente de containers (finalizer + ExecStopPost)
lib/state.sh         # leitura/escrita atômica de result.json
lib/logging.sh       # log do orquestrador + log por módulo
lib/runner.sh        # registro de módulos, dependências, finalizers
lib/reason-codes.sh  # catálogo de códigos de motivo
lib/docker.sh        # captura, parada e restauração de containers
lib/config.sh        # carregamento de configuração
lib/disk.sh          # espaço livre e verificação de mount, com timeout
modules/preflight.sh     # comandos, config, caminhos e relógio
modules/storage.sh       # monta discos por UUID, classifica o resultado do fsck
modules/smart.sh         # SMART por dispositivo (nunca bloqueia o backup)
modules/cleanup-pre.sh   # limpeza preventiva por espaço
modules/rsync.sh         # o snapshot local
modules/docker-stop.sh   # captura os containers ativos e para apenas esses
modules/docker-restore.sh # restaura os containers logo após o snapshot
modules/docker-start.sh  # finalizer que restaura os containers capturados
lib/cloud.sh             # wrappers do rclone e redação de tokens nos logs
modules/archive.sh       # cria o TAR, valida, calcula SHA-256, escreve o manifesto
modules/onedrive.sh      # upload para .partial, verifica, promove ao nome final
modules/retention.sh     # limpeza local e remota, nunca remove o mais recente
tests/               # suíte de testes Bats
```

### Ordem de execução

```
preflight -> storage -> smart -> cleanup-pre -> docker-stop -> rsync
          -> docker-restore -> archive -> onedrive
                                       -> retention
                            docker-start (finalizer)
                            report       (finalizer, placeholder até a Fase 5)
```

Os containers ficam parados apenas em volta do snapshot. O `docker-restore` traz os containers
de volta assim que o rsync retorna, então a compressão e o upload (que pode levar horas) correm
com os serviços de pé — a V2 mantinha tudo parado durante todo o processo e depois deixava um
timeout do TAR impedir o restart. O `docker-start` continua registado como finalizer, que é a
garantia para falha, sinal ou timeout.

O `smart` está fora de todos os agregados: um alerta de disco é reportado mas nunca degrada um
status que significa "o backup está utilizável".

### Estados reportados

O `result.json` traz quatro dimensões independentes, porque um upload falhado não pode ser
apresentado nem como sucesso limpo nem como backup falhado:

| dimensão | significado |
|----------|-------------|
| `backup_status` | o snapshot local é utilizável |
| `archive_status` | o TAR foi criado e validado |
| `cloud_status` | o TAR está no OneDrive, verificado |
| `docker_status` | os containers voltaram |

### Arquivo e OneDrive

O TAR é criado **depois** dos containers voltarem, com `tar -tzf` para integridade, tamanho e
SHA-256 registados, mais um manifesto ao lado (que inclui o status do snapshot de origem, para
uma recuperação saber se veio de um snapshot com avisos).

O upload usa `rclone copyto` direto para um nome `.partial`, verifica o objeto remoto (tamanho
mais o hash que o backend reportar) e só então renomeia para o nome final. Disso resulta a
invariante em que a retenção se apoia: **um ficheiro com nome final no OneDrive é um arquivo
completo e verificado**. Se a verificação falhar, o objeto fica em `.partial` para inspeção.

A retenção nunca remove o mais recente, local ou remoto, seja qual for a idade. Uploads
interrompidos em `.partial` são removidos acima de 24h — o limite existe para nunca apagar uma
transferência em curso.

### O que mudou no rsync

O resultado passa a vir do exit code real do rsync mais as mensagens do próprio rsync, e não de
procurar as palavras "error" ou "failed" no log de transferência — isso fazia a V2 reportar falha
por causa de ficheiros com nomes como `error.log`. Quando há erros, os caminhos afetados são
extraídos e aparecem individualmente no `result.json`.

| exit | significado | status |
|------|-------------|--------|
| 0 | completo | SUCCESS |
| 24 | ficheiros desapareceram durante a cópia (normal num sistema vivo) | WARNING |
| 23 | transferência parcial | WARNING |
| 25 | limite `--max-delete` atingido | WARNING |
| outro | falha real | FAILED |

Também saíram: `--progress` (inflava o log), `--compress` (custo de CPU inútil em cópia local) e
`--ignore-errors` (desativava a proteção do rsync contra apagar no destino quando houve erros de
leitura). As pastas incrementais passam de dia-do-mês (`07`) para data (`2026-07-26`).

### Garantia de recuperação do Docker

A V3 captura quais containers estavam rodando **antes** de parar qualquer coisa, e restaura
apenas esses. Containers que já estavam parados continuam parados — a V2 os iniciava
indevidamente porque usava `docker ps -a -q`.

A restauração tem três camadas independentes:

1. `modules/docker-start.sh`, registrado como finalizer, roda mesmo se módulos anteriores falharem
2. o `trap` do runner, para `SIGTERM`/`SIGINT`/`SIGHUP`
3. `ExecStopPost` no systemd, que dispara mesmo se o processo for morto ou estourar o timeout

Todas chamam o mesmo `bin/docker-recover`, que é idempotente: rodar sem estado pendente é um
no-op bem-sucedido. Para recuperar manualmente a qualquer momento:

```bash
sudo /opt/backup-system/bin/docker-recover
```

### Pré-requisitos para desenvolver/testar a V3

- `bash` 4+
- `jq` (leitura/escrita de `result.json`)
- `flock` (pacote `util-linux`, para o lock de execução concorrente)
- [Bats-core](https://github.com/bats-core/bats-core) (framework de testes)

Em Debian/Ubuntu/WSL:

```bash
sudo apt install jq util-linux bats
# ou, se o pacote bats do sistema for antigo, instalar o bats-core via git:
git clone https://github.com/bats-core/bats-core.git /tmp/bats-core
sudo /tmp/bats-core/install.sh /usr/local
```

### Relatório, email e agendamento

O relatório é gerado a partir do `result.json`, não de `grep` em logs. Roda como finalizer, então
é enviado em **toda** execução: sucesso, aviso, falha ou módulos pulados. Se o SMTP falhar, o
relatório vai para um spool em `/var/lib/backup-system/spool/` e um timer tenta reenviar a cada
15 minutos, desistindo depois de 24h.

**Ajustando o que gera alerta.** Num servidor com discos permanentemente degradados, um email de
falha todo dia deixa de ser lido. Códigos de motivo listados em `REPORT_ACKNOWLEDGED_CODES`
deixam de elevar a severidade do assunto:

```bash
REPORT_ACKNOWLEDGED_CODES="SMART_DEVICE_ALERT STORAGE_FSCK_UNCORRECTED"
```

Isso afeta **apenas o assunto**. Os achados continuam no corpo do relatório, numa seção
`CONDICOES CONHECIDAS`, e o relatório declara explicitamente que a severidade foi reduzida.
Esconder um disco em falha seria o oposto do propósito do sistema.

Um módulo só é rebaixado se **todos** os seus códigos estiverem reconhecidos. Reconhecer
"este disco tem setores maus" não silencia "e a montagem falhou" no mesmo módulo.

Substitui o `SMART_ALERT_LEVEL` da V2: `SMART_ALERT_LEVEL="INFO"` equivale a listar
`SMART_DEVICE_ALERT` aqui.

### Agendamento

O backup não roda mais no boot. O horário vem da configuração e é aplicado ao systemd:

```bash
# em backup.conf
BACKUP_ON_CALENDAR="*-*-* 06:30:00"

sudo /opt/backup-system/bin/backupctl apply-config
```

O comando valida a expressão com `systemd-analyze calendar` antes de escrever qualquer coisa —
uma expressão inválida gera um timer que nunca dispara, o que é indistinguível de um timer
funcionando até o dia em que o backup é necessário.

O `backup.timer` usa `Persistent=false`: se o servidor ligar depois do horário, o backup **não**
dispara na hora do arranque. A consequência disso é coberta pelo watchdog.

### Watchdog

Como uma execução perdida não gera email nenhum por si só, silêncio seria indistinguível de
sucesso. O `backup-watchdog.timer` verifica diariamente três coisas: se houve execução na janela
esperada, se alguma execução ficou presa em `RUNNING`, e se existe captura Docker pendente sem
execução ativa — este último significa que os containers podem estar parados agora.

Ele usa `Persistent=true`, ao contrário do `backup.timer`. A assimetria é deliberada: o backup
não deve rodar atrasado, mas a verificação de "o backup aconteceu?" tem que rodar mesmo se a
máquina estava desligada no horário.

### Comandos do operador

```bash
backupctl status         # resumo da última execução, sem esperar o email
backupctl apply-config   # aplica o horário configurado ao timer
backupctl flush-spool    # tenta reenviar relatórios pendentes
```

### Desativando a V2 na implantação

Ao implantar a V3, três comandos são necessários. Esquecer o segundo resulta em dois emails
contraditórios por dia:

```bash
sudo systemctl disable backup.service          # não dispara mais no boot
sudo systemctl disable --now backup-report.timer   # relatório antigo das 09:00
sudo systemctl enable --now backup.timer
sudo systemctl enable --now backup-mail-retry.timer backup-watchdog.timer
```

### Executando os testes

Três níveis, do mais seguro para o mais invasivo:

```bash
# 1. Suíte completa com um stub do docker. Determinística e segura em qualquer
#    máquina: nenhum container real é tocado.
bats tests/

# 2. Docker real, não destrutivo. Cria containers descartáveis "bkptest-*",
#    valida contra eles e remove no final. Não toca em nenhum outro container.
sudo bash tests/real-docker-check.sh

# 3. Docker real, DESTRUTIVO. Para TODOS os containers do host e restaura.
#    Exige confirmação explícita e termina sempre com tentativa de recuperação.
sudo bash tests/real-docker-fullhost.sh --yes-stop-everything
```

### Executando o pipeline de demonstração (self-test)

```bash
./bin/backup-run
```

Cria uma execução real em `/var/lib/backup-system/runs/<run-id>/result.json` (ou em
`$BACKUP_STATE_DIR` se definido). A partir da Fase 2 o pipeline executa a captura e a parada
reais dos containers, um placeholder no lugar do snapshot (será o rsync na Fase 3) e a
restauração real como finalizer.

**Atenção:** `bin/backup-run` para os containers de verdade. Em uma máquina com serviços
ativos, use `tests/real-docker-check.sh` em vez disso, que opera apenas em containers
descartáveis.

Os módulos de rsync, TAR, OneDrive e email ainda não existem — são implementados nas fases
seguintes do roadmap.
