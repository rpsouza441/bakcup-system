<!-- generated-by: gsd-doc-writer -->
# Desenvolvimento

## Ambiente

Desenvolva e teste em Linux ou WSL, pois o projeto depende de Bash, permissões
Unix, systemd e ferramentas de storage. Instale:

```bash
sudo apt install bash bats shellcheck jq rsync rclone smartmontools util-linux e2fsprogs
```

Clone o repositório e não crie `config/backup.conf` ou
`config/report.conf` com segredos. Esses nomes estão ignorados pelo Git; prefira
configurações descartáveis nos testes ou `/etc/backup-system` apenas no host.

## Organização do código

- `bin/`: entradas do operador;
- `lib/`: configuração, estado, logging, runner, cloud e implantação;
- `modules/`: etapas independentes do pipeline V3;
- `systemd/`: units instaladas;
- `config/`: exemplos sem credenciais;
- `tests/`: testes Bats, fixtures e verificações reais opt-in;
- `services/` e `backup-orchestrator.sh`: implementação legada, não é a entrada
  instalada da V3.

## Convenções

- Use Bash e padrões existentes, com variáveis entre aspas.
- Um módulo não deve abortar o processo inteiro. Ele declara `SUCCESS`,
  `WARNING`, `FAILED` ou deixa o runner traduzir seu código de saída.
- Registre causas por códigos estáveis em `lib/reason-codes.sh`.
- Grave dados estruturados em métricas, problemas e artefatos; logs são para
  diagnóstico humano.
- Preserve a restauração Docker em todo caminho de erro.
- Mantenha credenciais, emails reais, IPs e caminhos particulares fora do Git.
- Units pertencentes ao projeto devem chamar executáveis por
  `/opt/backup-system/current/`.

## Adicionando ou alterando um módulo

1. Use um script em `modules/` com responsabilidade única.
2. Carregue `lib/config.sh` e bibliotecas compartilhadas necessárias.
3. Emita um motivo registrado e contexto útil para avisos ou falhas.
4. Grave métricas e artefatos nos arquivos fornecidos pelo runner.
5. Registre o módulo e suas dependências em `bin/backup-run`.
6. Adicione testes Bats para sucesso, falha, dependências e efeitos colaterais.
7. Confirme que uma falha não impede os finalizadores Docker e email.

## Validação antes do commit

```bash
bash -n bin/* lib/*.sh modules/*.sh install.sh uninstall.sh
shellcheck bin/* lib/*.sh modules/*.sh install.sh uninstall.sh tests/real-*.sh
bats tests/
git diff --check
```

Testes que mexem no Docker real, systemd ou RTC não pertencem à execução comum.
Veja [TESTING.md](TESTING.md) e leia cada script antes de usar `sudo`.

## Alterações de implantação

O instalador deve continuar:

- preservando configurações existentes;
- validando units antes de trocar `current`;
- recusando instalação durante um backup ativo;
- não habilitando timers implicitamente;
- mantendo rollback e desinstalação não destrutivos.

Ao alterar config, atualize o exemplo e
[CONFIGURATION.md](CONFIGURATION.md) no mesmo commit.
