---
quick_id: 260801-h6m
status: complete
date: 2026-08-01
commit: b152bee
---

# Resumo: destino rclone independente do provedor

O pipeline V3 agora consome um remote previamente criado pelo operador com
`rclone config`. O backup não cria credenciais, não monta o remote e não depende
de OneDrive ou de outra implementação específica.

## Entregue

- Contrato principal `RCLONE_REMOTE`, `RCLONE_PATH`, `RCLONE_PARTIAL_DIR`,
  `RCLONE_CONFIG_FILE` e `RCLONE_DEEP_VERIFY`.
- Compatibilidade transitória com as variáveis antigas `ONEDRIVE_*`.
- Módulo e estado renomeados de `onedrive` para `cloud-upload`, com leitura
  compatível de resultados históricos nos relatórios.
- Códigos de motivo genéricos `CLOUD_*`.
- `backup.service` sem dependência de mount rclone.
- Units `rclone-onedrive-*` removidas da propriedade do instalador V3, para não
  alterar mounts eventualmente usados por outras aplicações.
- Exemplo e checklist de implantação atualizados para remote configurável.

## Verificação

- 314/314 testes Bats na suíte completa.
- 104/104 testes focados sobre o pacote final exato.
- ShellCheck limpo em binários, bibliotecas, módulos e instaladores.
- `bash -n` aprovado nos mesmos scripts.
- Testes executados em cópia temporária na VPS descartável, sem instalação do
  V3 e sem executar `rtcwake -m off`.

## Commit

`b152bee fix(phase-4): tornar destino rclone independente do provedor`

