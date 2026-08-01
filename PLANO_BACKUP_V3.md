# Plano de evolução do sistema de backup — v3

## 1. Objetivo

Construir e versionar, em outra máquina, uma nova versão do sistema de backup para depois instalar neste servidor.

Objetivos principais:

- executar em horário definido, não automaticamente no boot;
- desligar o servidor às 01:00 e programar religamento após um intervalo relativo, evitando dependência da hora incorreta da RTC/BIOS;
- impedir que falha em um módulo interrompa módulos independentes;
- garantir que containers originalmente ativos sejam reiniciados em qualquer saída, erro, sinal ou timeout;
- reduzir ao mínimo o tempo dos containers parados;
- integrar geração e envio do relatório por email ao fluxo principal;
- manter backup em arquivo único no OneDrive;
- manter Restic/Backrest fora deste fluxo e documentar sua implantação futura separada;
- produzir resultados verificáveis, sem interpretar nomes de arquivos como erros;
- permitir implantação e rollback por Git.

## 2. Diagnóstico da versão atual

### 2.1 Fluxo atual

O serviço `/etc/systemd/system/backup.service` executa:

```text
/opt/backup-system/backup-orchestrator.sh
```

Ordem atual:

```text
mounts → SMART → OneDrive → Docker stop → rsync → TAR → OneDrive → limpeza → Docker start → resumo
```

### 2.2 Problemas confirmados

1. `backup.service` está habilitado no boot.
2. `TimeoutStartSec=7200` mata o processo após duas horas.
3. `set -e` e saídas antecipadas tornam o fluxo frágil.
4. Docker start está no fim do fluxo normal, sem recuperação forte para `TERM`/timeout.
5. Todos os containers são parados e depois todos são iniciados, inclusive containers antes inativos.
6. Containers permanecem parados durante compressão, validação e upload cloud.
7. `cp` para mount rclone usa cache VFS e timeout curto; retries truncam o arquivo anterior.
8. Upload parcial pode aparecer como `upload succeeded` no rclone.
9. Verificação do rsync procura `error|failed` no texto do log e gera falso positivo por nomes de arquivos.
10. Relatório/email roda em serviço e timer separados, horas depois.
11. Lock usa arquivo com PID em vez de `flock`.
12. Logs do rsync usam `--progress` e fizeram o log agregado crescer muito.
13. Limpeza não executa quando o orquestrador morre antes da fase correspondente.
14. Não existe timer diário do backup; ele roda por estar habilitado no boot.
15. Cron desliga servidor às 01:00. Boots observados ocorrem por volta das 03:00.

### 2.3 Risco de hardware fora do fluxo

Antes de confiar na nova rotina, tratar discos com SMART ruim:

- storage1: 200 setores pendentes, 200 offline uncorrectable e 1086 erros ATA;
- storage0: 8 setores pendentes e muitos erros CRC;
- storage3: disco muito antigo, erros reportados e CRC.

Esses alertas não causaram o timeout analisado, mas ameaçam os backups.

## 3. Decisões de arquitetura

### 3.1 Independência significa isolamento de falhas

Módulos não devem abortar todo o fluxo por falha. Ainda existem dependências reais:

- rsync precisa do storage de destino;
- TAR precisa de snapshot local válido;
- upload precisa de TAR válido;
- verificação cloud precisa de upload concluído;
- Docker start precisa ocorrer depois do trecho que exige containers parados.

Regra:

```text
falha de requisito → módulo dependente vira SKIPPED
falha de módulo → módulos independentes continuam
finalização Docker + relatório → sempre executam
```

Não usar `set -e` como controlador do fluxo principal. Cada módulo devolve código, status e mensagem; orquestrador agrega resultados.

### 3.2 Regra de continuidade obrigatória

Nenhum módulo pode chamar `exit` para encerrar o orquestrador. Módulos executam em subprocessos; seus códigos são capturados pelo runner.

Comportamento obrigatório:

```text
módulo falhou
  → registrar FAILED
  → continuar fila
  → dependente sem requisito vira SKIPPED
  → independente executa normalmente
  → Docker recovery executa
  → email diário executa
  → serviço retorna status agregado somente no final
```

Estrutura conceitual:

```bash
run_module preflight
run_module storage
run_module smart
run_module cleanup_pre

run_module docker_stop
run_module rsync
run_finalizer docker_start

run_module_if_success rsync archive
run_module_if_success archive onedrive_upload
run_module_if_success onedrive_upload onedrive_verify
run_module retention

run_finalizer email
finish_with_aggregate_status
```

`run_module` nunca propaga falha como encerramento do shell. `run_finalizer` executa mesmo após `FAILED`, `SIGTERM` ou timeout, com segunda proteção em `ExecStopPost` para Docker.

### 3.3 Estados padronizados

Cada módulo registra:

```text
PENDING | RUNNING | SUCCESS | WARNING | FAILED | SKIPPED
```

Campos mínimos:

```text
name
status
started_at
finished_at
duration_seconds
exit_code
summary
log_file
artifacts
```

Salvar estado da execução em JSON, por exemplo:

```text
/var/lib/backup-system/runs/2026-07-14T063000-0300/result.json
```

Email e relatório devem ler esse JSON, não inferir resultado pesquisando palavras no log.

## 4. Fluxo proposto

```text
1. preflight
2. mounts físicos
3. SMART
4. espaço e limpeza preventiva
5. capturar containers ativos
6. parar somente containers capturados
7. rsync/snapshot local consistente
8. reiniciar containers imediatamente
9. criar TAR do snapshot local
10. validar TAR local
11. upload TAR direto via rclone para OneDrive
12. verificar objeto remoto
13. retenção local/OneDrive
14. relatório e email
15. finalização e métricas
```

### 4.1 Redução de indisponibilidade

Containers ficam parados somente nas etapas 6 e 7. TAR, validação, OneDrive, limpeza cloud e email rodam após Docker voltar.

Para bancos de dados, avaliar futuramente dumps nativos antes do rsync:

- PostgreSQL: `pg_dump`/`pg_dumpall`;
- MariaDB/MySQL: `mariadb-dump`/`mysqldump`;
- MongoDB: `mongodump`.

Primeira versão pode manter rsync a frio para reduzir mudança, mas deve limitar a janela parada.

## 5. Garantia de recuperação do Docker

### 5.1 Capturar estado inicial

Antes da parada:

```text
docker ps --format '{{.ID}}'
```

Salvar IDs e nomes em arquivo de estado da execução. Reiniciar somente essa lista.

### 5.2 Três camadas de proteção

1. Função normal `docker_restore` logo após rsync.
2. `trap` para `EXIT INT TERM HUP`, idempotente.
3. `ExecStopPost=` no unit systemd chamando helper idempotente de recuperação.

Exemplo conceitual:

```ini
[Service]
Type=oneshot
ExecStart=/opt/backup-system/bin/backup-run
ExecStopPost=/opt/backup-system/bin/docker-recover --state /run/backup-system/docker-running.list
TimeoutStartSec=6h
TimeoutStopSec=10min
KillMode=control-group
```

`docker-recover` deve:

- retornar sucesso quando não houver estado pendente;
- validar IDs ainda existentes;
- iniciar somente containers originalmente ativos;
- registrar falhas individuais sem parar nos primeiros erros;
- remover estado apenas depois da recuperação confirmada.

### 5.3 Watchdog opcional

Criar timer separado que verifica arquivo de estado pendente e containers parados. Serve como última defesa se processo e systemd falharem.

## 6. Agendamento independente do boot

### 6.1 Backup timer

Desabilitar execução no boot:

```text
systemctl disable backup.service
```

Criar `backup.timer`. O horário não ficará fixo no arquivo distribuído: será definido em configuração e aplicado como drop-in systemd.

Configuração desejada:

```text
BACKUP_ON_CALENDAR="*-*-* 06:30:00"
```

Comando administrativo futuro:

```text
backupctl apply-config
```

Esse comando valida a expressão com `systemd-analyze calendar`, escreve `/etc/systemd/system/backup.timer.d/schedule.conf`, executa `daemon-reload` e reinicia somente o timer. O repositório público contém apenas valor de exemplo.

Unit/drop-in resultante:

```ini
[Unit]
Description=Agenda diária do backup

[Timer]
OnCalendar=*-*-* 06:30:00
Persistent=false
AccuracySec=1min
RandomizedDelaySec=0
Unit=backup.service

[Install]
WantedBy=timers.target
```

Valor default confirmado: 06:30, dando 30 minutos para boot, rede, Docker, discos USB e NTP estabilizarem. Pode ser alterado pela configuração sem editar código.

`Persistent=false` é intencional: se servidor ligar depois do horário, backup não dispara imediatamente no boot. A ausência da execução deve gerar alerta por watchdog/relatório diário.

### 6.2 Proteção contra relógio ainda incorreto

Adicionar preflight:

- exigir `systemd-time-wait-sync.service` ou `timedatectl show -p NTPSynchronized`;
- validar ano/data dentro de faixa plausível;
- aguardar NTP por tempo limitado;
- falhar apenas módulo principal se relógio continuar inválido;
- ainda executar relatório e recuperação Docker.

## 7. Desligamento e wake relativo

O nome provável do recurso é RTC wake alarm, usado pelo comando `rtcwake`.

Objetivo:

```text
01:00 → programar wake relativo de 5 horas → desligar → wake próximo de 06:00
```

Usar intervalo relativo evita depender da hora absoluta errada da RTC, desde que relógio físico mantenha contagem estável durante desligamento.

### 7.1 Primeiro testar sem desligar

Neste servidor, `rtcwake` não está atualmente disponível no PATH. Em Debian/Ubuntu normalmente pertence ao pacote `util-linux`.

Testes planejados:

```bash
sudo rtcwake -m show
sudo rtcwake -m no -s 300
cat /proc/driver/rtc
```

Depois testar wake real numa janela acompanhada:

```bash
sudo rtcwake -m off -s 300
```

Somente após teste de 5 minutos funcionar, configurar intervalo produtivo de 18000 segundos.

### 7.2 Serviço/timer de power cycle

Criar timer às 01:00 e serviço dedicado. Não manter shutdown em crontab.

Conceito:

```ini
[Service]
Type=oneshot
ExecStart=/usr/sbin/rtcwake -m off -s 18000
```

Antes de desligar:

- não desligar se backup estiver ativo;
- sincronizar discos;
- registrar wake programado;
- opcionalmente enviar alerta se RTC wake não puder ser configurado.

Manter fallback BIOS até `rtcwake` ser testado por vários dias.

### 7.3 Economia de energia

Fora do escopo desta atualização. Medição e decisão sobre manter desligamento diário serão feitas separadamente.

## 8. OneDrive: manter arquivo único

### 8.1 Não usar `cp` no mount VFS

Upload deve chamar rclone diretamente:

```text
rclone copyto /storage2/DATA/arquivo.tar.gz onedrive:SERVER-BACKUP/.partial/arquivo.tar.gz
```

Depois:

1. confirmar código de saída;
2. comparar tamanho local/remoto;
3. usar `rclone check` quando backend permitir hash compatível;
4. mover remoto de `.partial` para nome final somente após validação;
5. nunca tratar upload assíncrono do mount como sucesso do backup.

Mount OneDrive pode continuar para usos interativos, mas backup não depende dele.

### 8.2 Formato TAR

Manter um arquivo por execução evita milhares de arquivos no cliente Windows.

Avaliar:

- `tar.zst`: normalmente mais rápido, exige suporte zstd;
- `tar.gz`: máxima compatibilidade, mais CPU/tempo;
- TAR dividido em volumes: só se limite de upload exigir.

Nome sugerido:

```text
server-data_YYYY-MM-DDTHH-MM-SS_HOST.tar.gz
```

Gerar manifesto separado pequeno:

```text
nome
tamanho
SHA-256
data UTC
origem
resultado
```

### 8.3 Retenção

Preservar política configurada hoje:

- TAR local em `/storage2/DATA`: `TAR_RETENTION_DAYS=4`;
- TAR OneDrive em `SERVER-BACKUP`: `TAR_RETENTION_DAYS=4`;
- pastas diárias incrementais do rsync: `DAILY_BACKUP_RETENTION=5`;
- logs: `LOG_RETENTION_DAYS=30`.

Melhorias sem mudar quantidade de dias:

- nunca remover último backup remoto válido;
- limpeza só considera artefatos validados, nunca `.partial` recente;
- limpar `.partial` antigo em módulo próprio;
- registrar cada remoção no resultado estruturado;
- permitir valores diferentes para TAR local e TAR OneDrive no futuro, mantendo ambos em 4 por padrão na primeira versão.

## 9. Restic direto em S3 — projeto separado após a v3

Restic/Backrest não terá interação com este script. Será implantado depois, com timer, estado, credenciais, logs e política próprios.

### 9.1 Separar responsabilidades

- TAR OneDrive: recuperação manual simples e arquivo único compatível com Windows.
- Restic S3: histórico incremental, deduplicação, criptografia, retenção e restore granular, em rotina independente.
- rsync local: recuperação rápida dentro do servidor/rede local.

Isso forma estratégia próxima de 3-2-1, desde que S3 esteja fora do mesmo domínio de falha.

### 9.2 Por que preferir Restic CLI direto em vez de Backrest como executor

Backrest é uma camada de orquestração e interface sobre Restic. O formato, criptografia, deduplicação e integridade continuam sendo do Restic. Para este servidor, Restic direto oferece:

- menos componentes entre dados e backup;
- funcionamento mesmo quando Docker ou o container Backrest estiverem indisponíveis;
- configuração declarativa versionável com systemd e arquivos `.example`;
- exit codes e JSON oficiais mais fáceis de monitorar;
- atualização e rollback independentes da interface;
- teste manual reproduzível com o mesmo comando usado pelo timer;
- menor risco de dois agendadores executarem `backup`, `forget` ou `prune` simultaneamente;
- recuperação possível em qualquer máquina apenas com Restic, credenciais e senha do repositório.

Recomendação:

```text
Restic CLI = único escritor/agendador do repositório
Backrest = opcional para consulta/restore, sem planos concorrentes
```

Se Backrest for usado para administrar o mesmo repositório, desabilitar agendamentos duplicados e validar compatibilidade da versão. Locks do Restic ajudam, mas não substituem responsabilidade clara por `forget/prune`.

### 9.3 Fonte e consistência

Fonte decidida:

```text
/srv/DATA
```

Restic consegue ler `/srv/DATA` diretamente; não precisa do snapshot rsync para deduplicação ou versionamento. Vantagens:

- remove uma cópia intermediária da cadeia cloud;
- captura caminho original;
- evita depender de storage2 para backup S3;
- reduz atraso entre dado atual e snapshot Restic.

Limite: copiar arquivos brutos de bancos enquanto estão ativos pode gerar snapshot logicamente inconsistente. Como cada compose já possui serviço próprio de dump, plano futuro deve:

1. confirmar que dumps terminaram antes do Restic;
2. incluir dumps e configurações no backup;
3. excluir diretórios brutos de bancos quando o dump for cópia oficial;
4. ou usar hooks por stack para quiesce/dump quando necessário;
5. testar restore dos dumps, não apenas existência dos arquivos.

### 9.4 Repositório AWS S3

Nunca versionar credenciais. Usar `EnvironmentFile` root-only ou systemd credentials.

Variáveis típicas:

```text
RESTIC_REPOSITORY
RESTIC_PASSWORD_FILE
AWS_ACCESS_KEY_ID
AWS_SECRET_ACCESS_KEY
AWS_DEFAULT_REGION
```

Configurar:

- bucket dedicado;
- usuário/chave com acesso somente ao bucket/prefixo;
- criptografia do Restic;
- versionamento/object lock conforme custo e política;
- lifecycle S3 compatível com Restic — nunca expirar ou apagar pack files arbitrariamente pelo lifecycle;
- teste mensal de restore;
- `restic check` periódico;
- `forget --prune` em janela separada ou frequência menor.

### 9.5 Cuidado com cold storage/tiering

Não mover automaticamente todo repositório Restic ativo para Glacier/Deep Archive na primeira implantação.

Motivos:

- repositório Restic possui muitos pack files imutáveis e metadados;
- `prune` pode baixar e reenviar packs parcialmente usados;
- `check --read-data` lê packs;
- restore pode precisar de muitos objetos espalhados;
- objetos em Archive Access/Deep Archive exigem restore AWS antes de leitura;
- suporte Restic a cold storage está documentado como experimental/alpha;
- recuperação pode levar horas e exigir tratamento especial por objeto.

Estratégia inicial recomendada:

```text
S3 Intelligent-Tiering sem Archive Access/Deep Archive Access opcional
```

Assim AWS pode usar Frequent, Infrequent e Archive Instant Access mantendo baixa latência. Depois de medir custo e validar restore em laboratório, avaliar cold tiers opcionais para outro repositório de arquivo ou para cópias imutáveis fechadas, não para o repositório Restic ativo principal.

### 9.6 Retenção Restic sugerida

Ponto inicial:

```text
7 diários
4 semanais
12 mensais
2 anuais
```

Ajustar após medir volume, deduplicação, custo S3 e tempo de prune.

## 10. Email integrado

Email atual localizado:

```text
backup-report.timer (09:00, Persistent=true)
  → backup-report.service
  → /opt/backup-system/report-generator.sh
  → /opt/backup-system/services/report/send-email.sh
  → /usr/bin/msmtp
  → /etc/msmtprc
```

Config atual fica em `/opt/backup-system/config/report.conf`; destinatário real não deve entrar no repositório público. Há também projeto legado em `/home/suporte/backup-report`, mas unit instalado usa fluxo modular de `/opt/backup-system`.

Logs confirmam envios bem-sucedidos históricos. Execuções recentes ficam apenas em `Gerando relatório de backup...`, sem confirmação final, e relatórios deixaram de ser produzidos diariamente. V3 deve corrigir isso e colocar timeout em chamadas que consultam mounts externos.

Problemas adicionais confirmados no relatório de 11 de julho:

- marcou `TAR: OK` apenas porque o TAR local foi criado, mesmo com falha no upload OneDrive;
- `BACKUP_STATUS=WARNING` não rebaixou `OVERALL_STATUS`, então resumo exibiu sucesso;
- consultas `df`/`du`, inclusive contra mounts rclone, não têm timeout;
- `set -e` pode encerrar geração antes do envio;
- logs não têm timestamp por linha, dificultando correlacionar qual execução ficou presa.

Na v3, estados `archive_local`, `onedrive_upload` e `onedrive_verify` serão independentes. Sucesso local nunca será apresentado como sucesso cloud.

Email será módulo interno do backup, executado diariamente em toda execução, inclusive quando houver falhas ou módulos pulados. Deve ser última etapa normal e também estar registrado como finalizer obrigatório. Depois da migração, `backup-report.timer` separado deve ser desabilitado para evitar email duplicado.

Se o processo receber `SIGTERM` durante módulo demorado, finalizer deve primeiro restaurar Docker e depois tentar gerar/enviar relatório parcial usando estado já persistido. Se não houver tempo para SMTP, mensagem entra em spool e timer de retry envia depois.

Conteúdo mínimo:

- ID da execução;
- horário e duração;
- status geral;
- tabela por módulo;
- containers: capturados, parados, restaurados e falhos;
- rsync: exit code e estatísticas reais;
- TAR: nome, tamanho e hash;
- OneDrive: tamanho/hash remoto e validação;
- SMART: alertas por serial/UUID;
- espaço antes/depois;
- caminhos dos logs;
- motivo de módulos `SKIPPED`.

Status geral:

```text
SUCCESS: todos módulos obrigatórios concluídos
WARNING: backup principal válido, mas módulo opcional falhou
FAILED: nenhum backup válido ou Docker não restaurado
```

Se email falhar, registrar em spool local e tentar novamente por timer pequeno separado. Isso mantém email integrado ao resultado sem perder alerta por falha SMTP transitória.

## 11. Logs e observabilidade

### 11.1 Estrutura

```text
/var/log/backup-system/runs/<run-id>/orchestrator.log
/var/log/backup-system/runs/<run-id>/modules/<module>.log
/var/lib/backup-system/runs/<run-id>/result.json
/var/lib/backup-system/latest -> <run-id>
```

### 11.2 Regras

- não usar `--progress` em serviço não interativo;
- rotacionar logs por tamanho e idade;
- registrar exit code real de cada comando;
- redigir URLs com tokens antes de incluir em relatório;
- não registrar credenciais, headers ou `tempauth` do OneDrive;
- timestamps em ISO 8601 com timezone;
- duração calculada com relógio monotônico;
- manter resumo pequeno no journal systemd.

### 11.3 Saúde diária

Timer independente verifica:

- última execução esperada existe;
- último resultado não está `RUNNING` há tempo excessivo;
- Docker state file não ficou pendente;
- existe pelo menos um backup local válido;
- existe pelo menos um TAR OneDrive validado;
- storage não está abaixo do mínimo livre.

## 12. Estrutura proposta do repositório Git

```text
backup-system/
├── README.md
├── CHANGELOG.md
├── install.sh
├── uninstall.sh
├── bin/
│   ├── backup-run
│   ├── backup-module
│   ├── docker-recover
│   └── power-cycle
├── lib/
│   ├── common.sh
│   ├── state.sh
│   ├── logging.sh
│   └── notify.sh
├── modules/
│   ├── preflight.sh
│   ├── storage.sh
│   ├── smart.sh
│   ├── cleanup-pre.sh
│   ├── docker-stop.sh
│   ├── rsync.sh
│   ├── docker-start.sh
│   ├── archive.sh
│   ├── onedrive.sh
│   ├── retention.sh
│   └── email.sh
├── config/
│   ├── backup.conf.example
│   ├── excludes.example
│   └── retention.conf.example
├── systemd/
│   ├── backup.service
│   ├── backup.timer
│   ├── backup-watchdog.service
│   ├── backup-watchdog.timer
│   ├── power-cycle.service
│   └── power-cycle.timer
├── tests/
│   ├── unit/
│   ├── integration/
│   └── fixtures/
└── docs/
    ├── architecture.md
    ├── recovery.md
    ├── restore-tests.md
    └── deployment.md
```

Shell deve passar em:

```text
shellcheck
shfmt --diff
bats tests
```

## 13. Configuração e segredos

Separar:

- configuração pública versionada em `.example`;
- configuração real em `/etc/backup-system/`;
- segredos root-only em `/etc/backup-system/credentials/`;
- estado mutável em `/var/lib/backup-system/`;
- logs em `/var/log/backup-system/`;
- runtime/locks em `/run/backup-system/`.

Não colocar no Git:

- senha Restic;
- chaves S3;
- configuração rclone com tokens;
- senha SMTP;
- logs reais com URLs autenticadas;
- manifests que revelem caminhos sensíveis, se repositório for público.

## 14. Estratégia de implementação

### Fase A — Fundação

- criar repositório e estrutura;
- implementar logging, state JSON, lock com `flock` e runner de módulos;
- remover controle global via `set -e`;
- criar testes do agregador de estados.

Critério: falha simulada em qualquer módulo não impede finalizer e email.

### Fase B — Segurança Docker

- capturar lista inicial;
- stop/start idempotentes;
- traps;
- `ExecStopPost`;
- teste com `SIGTERM`, timeout e processo morto.

Critério: containers inicialmente ativos voltam; containers inicialmente parados continuam parados.

### Fase C — Backup local

- adaptar mounts, SMART, espaço, limpeza e rsync;
- usar exit codes reais;
- remover falso positivo do grep;
- iniciar Docker logo após rsync.

Critério: snapshot local restaurável e downtime medido.

### Fase D — TAR e OneDrive

- gerar TAR após Docker restaurado;
- SHA-256 local;
- `rclone copyto` direto;
- staging `.partial`;
- verificação remota;
- retenção somente de backups validados.

Critério: tamanho/hash remoto conferido e nenhum arquivo parcial com nome final.

### Fase E — Agendamento e power cycle

- instalar `backup.timer`;
- desabilitar backup no boot;
- testar NTP preflight;
- instalar/testar `rtcwake` por 5 minutos;
- criar timer de power cycle;
- remover cron shutdown somente após validação.

Critério: sete ciclos seguidos com wake, backup e email corretos.

### Fase F — Produção

- rodar v2 e v3 inicialmente em modo controlado, sem duas rotinas pararem Docker ao mesmo tempo;
- comparar resultados;
- ativar v3;
- manter pacote/commit anterior para rollback;
- documentar recuperação manual.

## 15. Matriz mínima de testes

| Cenário | Resultado esperado |
|---|---|
| storage2 ausente | rsync/TAR/OneDrive skipped; Docker intact; email enviado |
| OneDrive fora | backup local continua; Docker restaurado |
| rsync falha | Docker restaurado; TAR dependente skipped; email enviado |
| TAR falha | Docker já está ativo; OneDrive skipped; email enviado |
| upload excede horas | somente módulo cloud termina por timeout; fluxo finaliza |
| `SIGTERM` durante rsync | trap e ExecStopPost restauram Docker |
| um container não inicia | demais iniciam; falha individual reportada |
| container já estava parado | continua parado |
| email falha | resultado salvo e mensagem entra em retry/spool |
| relógio incorreto | aguarda NTP; não cria nomes com data inválida |
| execução concorrente | segunda execução rejeitada por `flock` |
| arquivo remoto parcial | fica em `.partial`; nunca recebe nome final |
| storage quase cheio | limpeza preventiva ou módulo skipped seguro |

## 16. Implantação a partir da máquina de desenvolvimento

Fluxo sugerido:

```text
feature branch → testes → commit → push → pull/clone no servidor → install.sh --dry-run → backup config → install → daemon-reload → testes manuais → habilitar timers
```

Instalador deve:

- validar dependências;
- criar usuários/diretórios/permissões;
- preservar configs existentes;
- instalar em diretório versionado ou usar symlink `current`;
- executar `systemd-analyze verify` nos units;
- oferecer `--dry-run`;
- nunca habilitar timer automaticamente sem opção explícita;
- registrar versão/commit instalado.

Rollback:

```text
desabilitar timers v3 → apontar current para versão anterior → daemon-reload → testar serviço → reabilitar timer
```

## 17. Ações urgentes antes da v3

1. Garantir containers atuais novamente ativos.
2. Não considerar TARs OneDrive de 7, 11, 12, 13 e 14 de julho válidos sem validação.
3. Preservar pelo menos um TAR local validado.
4. Substituir/investigar storage1 com 200 setores pendentes e irrecuperáveis.
5. Verificar cabos/cases/alimentação USB pelos erros CRC.
6. Manter log diagnóstico privado; contém URLs temporárias autenticadas.
7. Liberar espaço no storage2 de forma controlada, após confirmar cópias válidas.

## 18. Decisões fechadas e pontos pendentes

Decidido:

- horário editável por configuração, aplicado ao timer systemd;
- horário default confirmado: 06:30;
- manter rsync local em storage2 e TAR local + OneDrive;
- manter retenção atual: TAR 4 dias, pastas rsync 5 dias, logs 30 dias;
- Backrest/Restic fora deste script;
- Restic futuro usa `/srv/DATA` e AWS S3;
- recomendar Restic CLI direto como executor;
- manter parada global curta na primeira v3;
- preparar evolução para processar cada stack/compose separadamente;
- reutilizar fluxo `msmtp` atual como módulo interno/finalizador;
- enviar email diariamente em toda execução, inclusive warning/falha;
- consumo/desligamento fora desta atualização;
- repositório Git público.

Para evolução por compose, criar manifesto futuro:

```text
stack name
compose file/project
source paths
dump hook
containers to stop
containers originally running
restore/start hook
timeout
```

Assim cada stack pode executar dump, parar somente seus containers, sincronizar seus caminhos e voltar antes da próxima stack.

Ainda precisa decidir durante implementação:

1. Na primeira v3, relatório será texto simples como hoje ou HTML simples com tabela?

## 19. Critério de sucesso da v3

Projeto concluído quando:

- backup não dispara no boot;
- horário é controlado por timer;
- wake relativo funciona por sete dias;
- falha de qualquer módulo não impede Docker recovery e relatório;
- containers ficam parados somente durante janela necessária;
- OneDrive contém somente arquivos finais completos e verificados;
- relatório único chega após cada execução;
- testes de `SIGTERM`, timeout, storage ausente e OneDrive fora passam;
- implantação e rollback funcionam a partir de commit Git identificado.
