<!-- generated-by: gsd-doc-writer -->
# Arquitetura

O Backup System V3 é um pipeline modular executado por uma unit `oneshot` do
systemd. Bash coordena a execução, JSON mantém o estado e ferramentas padrão do
Linux realizam as operações de disco, Docker, arquivo, rclone e email.

## Componentes

```mermaid
flowchart TD
    T["backup.timer"] --> S["backup.service"]
    S --> R["bin/backup-run"]
    R --> M["módulos do pipeline"]
    M --> J["result.json"]
    M --> L["logs por módulo"]
    M --> A["snapshot e arquivo local"]
    M --> C["objeto rclone verificado"]
    J --> E["relatório e email"]
    S -->|"ExecStopPost"| D["docker-recover"]
    W["backup-watchdog.timer"] --> J
    Q["backup-mail-retry.timer"] --> P["spool de email"]
```

| Área | Arquivos principais | Responsabilidade |
|---|---|---|
| entrada | `bin/backup-run` | lock, registro dos módulos e resultado final |
| execução | `lib/runner.sh` | dependências, status, finalizadores e sinais |
| estado | `lib/state.sh` | escrita atômica de `result.json` |
| logs | `lib/logging.sh` | log do orquestrador e de cada módulo |
| configuração | `lib/config.sh` | carrega config externa e aplica padrões |
| operação | `modules/*.sh` | uma responsabilidade de backup por módulo |
| controle | `bin/backupctl` | status, agenda e spool |
| implantação | `install.sh`, `lib/deploy.sh` | releases imutáveis e seleção atômica |

## Ordem do pipeline

1. `preflight` valida comandos, configuração, caminhos e relógio.
2. `storage` localiza UUIDs, verifica e monta discos.
3. `smart` coleta saúde e temperatura; seus alertas não entram nos agregados.
4. `cleanup-pre` tenta liberar espaço com regras conservadoras.
5. `docker-stop` captura e para apenas containers ativos.
6. `rsync` atualiza `DATA_DEST/Atual` e guarda versões substituídas na pasta
   datada.
7. `docker-restore` devolve os serviços imediatamente após o snapshot.
8. `archive` comprime o snapshot, testa o TAR e calcula SHA-256.
9. `cloud-upload` envia para staging, verifica e promove no remote.
10. `retention` limpa artefatos antigos sem remover o último válido.
11. `docker-start` é um finalizador idempotente de segurança.
12. `email` roda depois do cálculo do resultado e entrega ou guarda o relatório.

Dependências malsucedidas produzem `SKIPPED`; elas não encerram o processo de
forma abrupta. Finalizadores executam mesmo após falha ou sinal.

## Segurança Docker

A lista capturada fica temporariamente em
`/run/backup-system/docker-running.list`. A restauração tem três camadas:

1. `docker-restore` no caminho normal, logo após rsync;
2. `docker-start` como finalizador do runner;
3. `ExecStopPost` da unit chamando `docker-recover`.

`docker-recover` é idempotente e remove o estado pendente apenas depois de
tratar a captura. Containers que já estavam parados não aparecem nessa lista e
não devem ser iniciados.

## Estado e observabilidade

Cada execução recebe um ID e grava:

```text
/var/lib/backup-system/
├── latest -> runs/<run-id>
├── runs/<run-id>/result.json
└── spool/

/var/log/backup-system/
├── backup-service.log
├── reports/
└── runs/<run-id>/
    ├── orchestrator.log
    └── modules/
```

`result.json` contém timestamps, status, código de saída, motivo, problemas,
métricas e artefatos por módulo, além dos agregados `backup`, `archive`,
`cloud` e `docker`. Relatório e `backupctl status` leem esse estado em vez de
inferir sucesso pelo texto dos logs.

## Artefatos

O snapshot é um diretório navegável. O arquivo comprimido possui um manifesto
JSON com nome, tamanho, SHA-256, origem, host e execução. O upload usa um nome
temporário em `RCLONE_PARTIAL_DIR`; somente depois da verificação o objeto é
movido ao destino final e o manifesto é enviado.

## Instalação e configuração

Cada instalação cria `/opt/backup-system/releases/<release-id>` e troca
atomicamente o link `/opt/backup-system/current`. Units sempre apontam para
`current`. Configuração, credenciais, estado, logs e backups ficam fora da
release, portanto rollback de código não substitui dados do operador.

Veja [CONFIGURATION.md](CONFIGURATION.md) para os contratos de configuração e
[recovery.md](recovery.md) para os caminhos de falha.
