#!/bin/bash
# =============================================================================
# report.sh - Render the daily report from result.json (REP-01)
# =============================================================================
#
# Formatting, not analysis. Everything printed here is read from result.json.
# There is no log globbing, no grepping for phrases, and no `df`/`du` against an
# rclone mount - V2 did all three, and the last one is the likely reason reports
# stalled after printing "Gerando relatorio...".
#
# If something cannot be rendered from state, the fix belongs in the module that
# should have recorded it, not here.
#
# Body in Portuguese, matching the reports the operator already reads. Reason
# codes stay in English so they remain greppable and match the catalog.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_REPORT_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_REPORT_LOADED=1

_r_line() {
    printf -- '-----------------------------------------------------------------\n'
}

_r_dim_label() {
    case "$1" in
        backup) printf 'Backup local  ' ;;
        archive) printf 'Arquivo (TAR) ' ;;
        cloud) printf 'Destino rclone' ;;
        docker) printf 'Containers    ' ;;
    esac
}

_r_icon() {
    case "$1" in
        SUCCESS) printf '[OK]   ' ;;
        WARNING) printf '[AVISO]' ;;
        FAILED) printf '[ERRO] ' ;;
        SKIPPED) printf '[PULOU]' ;;
        *) printf '[?]    ' ;;
    esac
}

# -----------------------------------------------------------------------------
# report_render RESULT_JSON  -> report text on stdout
# -----------------------------------------------------------------------------
report_render() {
    local result="$1"

    local run_id started finished duration host overall
    run_id=$(jq -r '.run_id // "desconhecido"' "$result")
    started=$(jq -r '.started_at // "?"' "$result")
    finished=$(jq -r '.finished_at // "em andamento"' "$result")
    host="$(hostname -s 2>/dev/null || hostname)"
    overall=$(severity_overall "$result")

    duration="?"
    if [ "$finished" != "em andamento" ] && [ "$started" != "?" ]; then
        local s f
        s=$(date -d "$started" +%s 2>/dev/null || echo "")
        f=$(date -d "$finished" +%s 2>/dev/null || echo "")
        if [ -n "$s" ] && [ -n "$f" ]; then
            duration="$(( (f - s) / 60 ))min $(( (f - s) % 60 ))s"
        fi
    fi

    printf '=================================================================\n'
    printf ' RELATORIO DE BACKUP - %s\n' "$(date '+%d/%m/%Y')"
    printf ' Servidor: %s\n' "$host"
    printf ' Execucao: %s\n' "$run_id"
    printf '=================================================================\n\n'

    # -------------------------------------------------------------------------
    # Executive summary: the four dimensions, with their real statuses.
    # -------------------------------------------------------------------------
    printf '=== RESUMO ===\n\n'

    local dimension raw
    for dimension in backup archive cloud docker; do
        raw=$(severity_raw_dimension "$result" "$dimension")
        printf '%s %s: %s\n' "$(_r_icon "$raw")" "$(_r_dim_label "$dimension")" "$raw"
    done

    printf '\nInicio:  %s\n' "$started"
    printf 'Fim:     %s\n' "$finished"
    printf 'Duracao: %s\n' "$duration"

    printf '\n'
    _r_line
    printf 'STATUS GERAL: %s\n' "$overall"

    # A downgrade must be visible. Otherwise the operator cannot tell a quiet
    # day from a day where things were hidden from them (D-99).
    if severity_was_downgraded "$result"; then
        printf 'ATENCAO: a severidade foi reduzida por condicoes reconhecidas.\n'
        printf '         Ver a secao CONDICOES CONHECIDAS abaixo.\n'
    fi
    _r_line

    # -------------------------------------------------------------------------
    # Per-module table
    # -------------------------------------------------------------------------
    printf '\n\n=== MODULOS ===\n\n'
    printf '%-18s %-9s %8s  %s\n' "MODULO" "STATUS" "DURACAO" "MOTIVO"

    jq -r '
        .modules | to_entries[]
        | [ .key,
            (.value.status // "?"),
            ((.value.duration_seconds // "-") | tostring),
            (.value.reason_code // "") ]
        | @tsv
    ' "$result" | while IFS=$'\t' read -r name status dur reason; do
        printf '%-18s %-9s %7ss  %s\n' "$name" "$status" "$dur" "$reason"
    done

    # Skipped modules: always say which dependency caused it, since "SKIPPED"
    # alone tells the operator nothing actionable.
    local skipped
    skipped=$(jq -r '
        .modules | to_entries[]
        | select(.value.status == "SKIPPED")
        | "  \(.key): \(.value.summary // .value.reason_code // "sem detalhe")"
    ' "$result")
    if [ -n "$skipped" ]; then
        printf '\nModulos pulados e o motivo:\n%s\n' "$skipped"
    fi

    # -------------------------------------------------------------------------
    # Containers, by name. A count alone is not actionable.
    # -------------------------------------------------------------------------
    printf '\n\n=== CONTAINERS ===\n\n'
    local captured
    captured=$(jq -r '.modules["docker-stop"].summary // "sem dados"' "$result")
    printf 'Captura/parada: %s\n' "$captured"
    printf 'Restauracao:    %s\n' \
        "$(jq -r '.modules["docker-restore"].summary // .modules["docker-start"].summary // "sem dados"' "$result")"

    local dfail
    dfail=$(jq -r '
        [.modules["docker-stop"], .modules["docker-restore"], .modules["docker-start"]]
        | map(select(. != null) | .issues // []) | add // []
        | .[] | "  \(.code)  \(.context)"
    ' "$result")
    if [ -n "$dfail" ]; then
        printf '\nOcorrencias por container:\n%s\n' "$dfail"
    fi

    # -------------------------------------------------------------------------
    # Rsync: the real exit code and the recorded statistics
    # -------------------------------------------------------------------------
    printf '\n\n=== RSYNC ===\n\n'
    jq -r '
        .modules["rsync"] as $r
        | if $r == null then "sem dados" else
            "Status:      \($r.status)",
            "Exit code:   \($r.exit_code // "-")",
            "Motivo:      \($r.reason_code // "-")",
            "Arquivos:    total \($r.metrics.files_total // "-"), transferidos \($r.metrics.files_transferred // "-"), criados \($r.metrics.files_created // "-"), removidos \($r.metrics.files_deleted // "-")",
            "Bytes:       \($r.metrics.bytes_sent // "-")",
            "Snapshot:    \($r.metrics.snapshot_dir // "-")",
            "Incremental: \($r.metrics.backup_dir // "-")"
          end
    ' "$result"

    local rfiles
    rfiles=$(jq -r '
        (.modules["rsync"].issues // [])
        | map(select(.code == "RSYNC_FILE_ERROR"))
        | .[] | "  \(.context)"
    ' "$result")
    if [ -n "$rfiles" ]; then
        printf '\nArquivos com erro:\n%s\n' "$rfiles"
    fi

    # -------------------------------------------------------------------------
    # Archive
    # -------------------------------------------------------------------------
    printf '\n\n=== ARQUIVO LOCAL ===\n\n'
    jq -r '
        .modules["archive"] as $a
        | if $a == null then "sem dados" else
            "Status:  \($a.status)",
            "Nome:    \($a.metrics.archive_name // "-")",
            "Tamanho: \($a.metrics.size_bytes // "-") bytes",
            "SHA-256: \($a.metrics.sha256 // "-")",
            "Origem:  snapshot com status \($a.metrics.snapshot_status // "-")"
          end
    ' "$result"

    # -------------------------------------------------------------------------
    # Cloud. Local success is never presented as cloud success.
    # -------------------------------------------------------------------------
    printf '\n\n=== DESTINO RCLONE ===\n\n'
    jq -r '
        (.modules["cloud-upload"] // .modules["onedrive"]) as $o
        | if $o == null then "sem dados (upload nao executado)" else
            "Status:        \($o.status)",
            "Motivo:        \($o.reason_code // "-")",
            "Destino:       \($o.metrics.remote_path // "-")",
            "Tamanho local: \($o.metrics.local_size_bytes // "-")",
            "Tamanho remoto:\($o.metrics.remote_size_bytes // "-")",
            "Hash remoto:   \($o.metrics.remote_hashes // {} | to_entries | map("\(.key)=\(.value)") | join(" ") )",
            "Manifesto:     \($o.metrics.manifest_uploaded // "-")"
          end
    ' "$result"

    local verified
    verified=$(jq -r '(.modules["cloud-upload"] // .modules["onedrive"]).status // "AUSENTE"' "$result")
    if [ "$verified" = "SUCCESS" ]; then
        printf '\nO arquivo foi verificado no destino e promovido ao nome final.\n'
    else
        printf '\nATENCAO: nao existe copia verificada no destino rclone desta execucao.\n'
    fi

    # -------------------------------------------------------------------------
    # Retention
    # -------------------------------------------------------------------------
    printf '\n\n=== RETENCAO ===\n\n'
    jq -r '
        .modules["retention"] as $r
        | if $r == null then "sem dados" else
            "Status:            \($r.status)",
            "Removidos local:   \($r.metrics.local_removed // "-")",
            "Removidos remoto:  \($r.metrics.remote_removed // "-")",
            "Parciais removidos:\($r.metrics.partials_removed // "-")",
            "Limpeza remota:    \($r.metrics.remote_pruned // "-")"
          end
    ' "$result"

    # -------------------------------------------------------------------------
    # SMART and fsck: the hardware picture
    # -------------------------------------------------------------------------
    printf '\n\n=== DISCOS (SMART) ===\n\n'
    printf 'Status: %s\n' "$(jq -r '.modules["smart"].status // "sem dados"' "$result")"
    local smart
    smart=$(jq -r '(.modules["smart"].issues // [])[] | "  \(.code)  \(.context)"' "$result")
    [ -n "$smart" ] && printf '%s\n' "$smart" || printf 'Nenhum alerta.\n'

    printf '\n=== VERIFICACAO DE FILESYSTEM (fsck) ===\n\n'
    local fsck
    fsck=$(jq -r '
        (.modules["storage"].issues // [])
        | map(select(.code | startswith("STORAGE_FSCK")))
        | .[] | "  \(.code)  \(.context)"
    ' "$result")
    [ -n "$fsck" ] && printf '%s\n' "$fsck" || printf 'Nenhum achado.\n'

    # -------------------------------------------------------------------------
    # Acknowledged conditions. Suppressed from the subject, never from here.
    # -------------------------------------------------------------------------
    if severity_was_downgraded "$result"; then
        printf '\n\n=== CONDICOES CONHECIDAS ===\n\n'
        printf 'Os achados abaixo estao na lista REPORT_ACKNOWLEDGED_CODES e por isso\n'
        printf 'NAO elevaram a severidade do assunto. Eles continuam reais.\n\n'
        severity_suppressed_findings "$result" | while IFS=$'\t' read -r mod code; do
            printf '  %-18s %s\n' "$mod" "$code"
        done
    fi

    # -------------------------------------------------------------------------
    # Paths
    # -------------------------------------------------------------------------
    printf '\n\n=== ARQUIVOS E LOGS ===\n\n'
    printf 'Estado:  %s\n' "$result"
    printf 'Logs:    %s\n' "${BACKUP_RUN_LOG_DIR:-${BACKUP_LOG_DIR:-/var/log/backup-system}/runs/${run_id}}"
    local artifacts
    artifacts=$(jq -r '
        .modules | to_entries
        | map(.value.artifacts // []) | add // []
        | .[] | "  \(.kind): \(.path)"
    ' "$result")
    [ -n "$artifacts" ] && printf 'Artefatos:\n%s\n' "$artifacts"

    printf '\n=================================================================\n'
    printf 'Relatorio gerado em %s\n' "$(date '+%d/%m/%Y %H:%M:%S')"
    printf '=================================================================\n'
}

# -----------------------------------------------------------------------------
# report_write RESULT_JSON OUTPUT_FILE
# -----------------------------------------------------------------------------
report_write() {
    local result="$1"
    local output="$2"

    [ -f "$result" ] || return 1
    mkdir -p "$(dirname "$output")"
    report_render "$result" > "$output"
}
