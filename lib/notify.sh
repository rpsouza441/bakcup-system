#!/bin/bash
# =============================================================================
# notify.sh - Email delivery and the retry spool (REP-02, REP-03)
# =============================================================================
#
# Reuses V2's msmtp invocation, which was sound. The webhook fallback is gone:
# it existed but was never used (D-108).
#
# A transient SMTP failure must not lose the day's result, so a failed send is
# written to a spool that a small timer retries. The spool entry carries
# everything needed to resend, so the retry needs no other state.
# =============================================================================

# shellcheck disable=SC2317  # `exit 0` only runs if executed, not sourced
if [ -n "${__BACKUP_NOTIFY_LOADED:-}" ]; then
    return 0 2>/dev/null || exit 0
fi
__BACKUP_NOTIFY_LOADED=1

SPOOL_DIR="${SPOOL_DIR:-/var/lib/backup-system/spool}"
SPOOL_RETRY_MAX_AGE_HOURS="${SPOOL_RETRY_MAX_AGE_HOURS:-24}"
EMAIL_FROM="${EMAIL_FROM:-backup@localhost}"

# -----------------------------------------------------------------------------
# notify_available -> 0 when a send could be attempted at all
# -----------------------------------------------------------------------------
notify_msmtp_present() {
    command -v msmtp >/dev/null 2>&1
}

notify_recipient() {
    printf '%s\n' "${EMAIL:-}"
}

# -----------------------------------------------------------------------------
# notify_compose SUBJECT BODY_FILE RECIPIENT -> RFC822 message on stdout
# -----------------------------------------------------------------------------
notify_compose() {
    local subject="$1" body_file="$2" recipient="$3"

    printf 'To: %s\n' "$recipient"
    printf 'From: %s\n' "$EMAIL_FROM"
    printf 'Subject: %s\n' "$subject"
    printf 'Content-Type: text/plain; charset=UTF-8\n'
    printf 'X-Backup-Host: %s\n' "$(hostname -s 2>/dev/null || hostname)"
    printf '\n'
    cat "$body_file"
}

# -----------------------------------------------------------------------------
# notify_send SUBJECT BODY_FILE
#
# Returns 0 on delivery, 1 on a delivery failure, 2 when sending is impossible
# (no recipient configured), which callers report differently: a missing
# recipient is a configuration error worth failing on, while a refused relay is
# something the spool exists to survive.
# -----------------------------------------------------------------------------
notify_send() {
    local subject="$1" body_file="$2"
    local recipient
    recipient=$(notify_recipient)

    if [ -z "$recipient" ]; then
        echo "notify: no recipient configured (EMAIL is empty)" >&2
        return 2
    fi

    if [ ! -f "$body_file" ]; then
        echo "notify: body file $body_file does not exist" >&2
        return 2
    fi

    if ! notify_msmtp_present; then
        echo "notify: msmtp is not installed" >&2
        return 1
    fi

    if notify_compose "$subject" "$body_file" "$recipient" | msmtp "$recipient"; then
        echo "notify: delivered to $recipient"
        return 0
    fi

    echo "notify: delivery to $recipient failed" >&2
    return 1
}

# -----------------------------------------------------------------------------
# notify_spool SUBJECT BODY_FILE [TAG]
#
# Writes a self-contained entry: a header block followed by the body, so the
# retry can resend without consulting run state that may have been pruned.
# -----------------------------------------------------------------------------
notify_spool() {
    local subject="$1" body_file="$2" tag="${3:-run}"
    local recipient entry

    recipient=$(notify_recipient)
    mkdir -p "$SPOOL_DIR" || return 1

    entry="${SPOOL_DIR}/$(date +%s)-${tag}.mail"

    {
        printf 'X-Spool-Subject: %s\n' "$subject"
        printf 'X-Spool-Recipient: %s\n' "$recipient"
        printf 'X-Spool-Created: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'X-Spool-Body-Follows: 1\n'
        printf '\n'
        cat "$body_file"
    } > "$entry" || return 1

    echo "notify: spooled to $entry"
    printf '%s\n' "$entry"
}

# -----------------------------------------------------------------------------
# notify_flush_spool
#
# Oldest first, so the operator reads events in order. Entries older than the
# limit are discarded: beyond a day the content is stale and the next report is
# worth more than a backlog of old ones.
#
# Echoes a "sent=<n> expired=<n> pending=<n>" summary. Never returns non-zero
# for a delivery failure, since the whole point is to try again later.
# -----------------------------------------------------------------------------
notify_flush_spool() {
    local sent=0 expired=0 pending=0
    local entry subject recipient body

    [ -d "$SPOOL_DIR" ] || { echo "sent=0 expired=0 pending=0"; return 0; }

    local cutoff
    cutoff=$(( $(date +%s) - SPOOL_RETRY_MAX_AGE_HOURS * 3600 ))

    while IFS= read -r entry; do
        [ -n "$entry" ] || continue

        local stamp
        stamp=$(basename "$entry" | cut -d- -f1)
        if [ -n "$stamp" ] && [ "$stamp" -lt "$cutoff" ] 2>/dev/null; then
            echo "notify: discarding $entry (older than ${SPOOL_RETRY_MAX_AGE_HOURS}h)"
            rm -f "$entry"
            expired=$((expired + 1))
            continue
        fi

        subject=$(sed -n 's/^X-Spool-Subject: //p' "$entry" | head -1)
        recipient=$(sed -n 's/^X-Spool-Recipient: //p' "$entry" | head -1)
        [ -n "$recipient" ] || recipient=$(notify_recipient)

        body=$(mktemp)
        sed '1,/^$/d' "$entry" > "$body"

        if [ -z "$recipient" ] || ! notify_msmtp_present; then
            rm -f "$body"
            pending=$((pending + 1))
            continue
        fi

        if notify_compose "$subject" "$body" "$recipient" | msmtp "$recipient"; then
            echo "notify: resent $entry"
            rm -f "$entry"
            sent=$((sent + 1))
        else
            echo "notify: $entry still undeliverable"
            pending=$((pending + 1))
        fi
        rm -f "$body"
    done < <(find "$SPOOL_DIR" -maxdepth 1 -type f -name '*.mail' -printf '%T@ %p\n' \
        2>/dev/null | sort -n | cut -d' ' -f2-)

    echo "sent=$sent expired=$expired pending=$pending"
    return 0
}

# -----------------------------------------------------------------------------
# notify_send_or_spool SUBJECT BODY_FILE [TAG]
#
# Returns 0 delivered, 1 spooled, 2 impossible to send at all.
# -----------------------------------------------------------------------------
notify_send_or_spool() {
    local subject="$1" body_file="$2" tag="${3:-run}"
    local rc=0

    notify_send "$subject" "$body_file" || rc=$?

    case "$rc" in
        0) return 0 ;;
        2) return 2 ;;
        *)
            if notify_spool "$subject" "$body_file" "$tag" >/dev/null; then
                return 1
            fi
            return 2
            ;;
    esac
}
