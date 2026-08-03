---
status: resolved
trigger: "Backup V3 falha com PREFLIGHT_DEST_NOT_MOUNTED antes de storage montar os discos configurados por UUID"
created: 2026-08-03
updated: 2026-08-03
---

# Debug: storage before path validation

## Symptoms

- expected: uma execução após boot valida configuração, monta STORAGES por UUID, valida os destinos e continua somente quando seguro
- actual: preflight exige DATA_DEST já montado; storage é pulado por dependência
- error: `PREFLIGHT_DEST_NOT_MOUNTED` seguido de `storage: SKIPPED DEPENDENCY_FAILED`
- timeline: observado no primeiro ciclo automático após implantação V3 sem entradas em `/etc/fstab`
- reproduction: iniciar `backup.service` com `/storage1` e `/storage2` desmontados, UUIDs presentes e DATA_DEST/ARCHIVE_DIR sob esses mountpoints

## Current Focus

- hypothesis: confirmada — a validação que depende do efeito de storage estava registrada no predecessor do próprio storage
- test: grafo, módulos e testes de integração foram atualizados para `preflight → storage → preflight-paths`
- expecting: storages desmontados são montados antes da validação definitiva e a raiz continua bloqueada
- next_action: instalar a release em ambiente Linux e executar o ciclo manual documentado
- reasoning_checkpoint: preservar a proteção contra fallback para `/`; mover sua execução para depois da montagem
- tdd_checkpoint: regression coverage added

## Evidence

- `bin/backup-run` registrava `storage --depends preflight`.
- `modules/preflight.sh` chamava `disk_dest_on_mounted_storage "$DATA_DEST"`.
- Com o disco desmontado, `df` resolvia o caminho pela raiz e impedia o único
  módulo capaz de montar o disco.
- Testes de storage, validação pós-montagem, fronteira de caminho e integração
  foram adicionados; ShellCheck passou nos scripts alterados.

## Eliminated

## Resolution

- root_cause: dependência circular de efeito — preflight exigia o estado montado antes de executar storage
- fix: preflight básico sem estado de montagem; storage validado e seguro; `preflight-paths` pós-montagem; guarda independente de `ARCHIVE_DIR`
- verification: sintaxe Bash aprovada; 342 testes descobertos; cenários centrais executados no MSYS; execução Linux integral ainda necessária por limitações de flock/tar no Windows
- files_changed: pipeline, validação de storage, guards de destino, reason codes, fixtures, testes, README e guias operacionais
