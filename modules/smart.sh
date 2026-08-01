#!/bin/bash
# =============================================================================
# smart.sh - Collect SMART health per device (LOCAL-02)
# =============================================================================
#
# Reuses the genuinely valuable part of services/smart-check.sh: the device
# scan and the separate attribute handling for NVMe versus SATA/SAS. What
# changes is the output - one structured issues[] entry per device with alerts,
# instead of a text report meant to be grepped later (D-69).
#
# This module never returns FAILED and nothing depends on it (D-68): a dying
# disk must be reported loudly but must not stop the backup from being taken.
# It runs before docker-stop so its runtime never counts as downtime (D-67).
#
# Exit codes: 0 = SUCCESS, 2 = WARNING. Never 1.
# =============================================================================

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib/config.sh"

config_load "$SCRIPT_DIR" || true
config_apply_defaults

SMART_TEMP_WARN="${SMART_TEMP_WARN:-55}"

ISSUES=$(mktemp)
trap 'rm -f "$ISSUES"' EXIT

add_issue() { printf '%s\t%s\n' "$1" "$2" >> "$ISSUES"; }

emit() { # emit <reason> <summary>
    if [ -n "$1" ] && [ -n "${MODULE_REASON_FILE:-}" ]; then
        printf '%s\n' "$1" > "$MODULE_REASON_FILE"
    fi
    if [ -n "${MODULE_SUMMARY_FILE:-}" ]; then
        printf '%s\n' "$2" > "$MODULE_SUMMARY_FILE"
    fi
    if [ -n "${MODULE_ISSUES_FILE:-}" ] && [ -s "$ISSUES" ]; then
        jq -R -s -c '
            split("\n") | map(select(length > 0)) | map(split("\t"))
            | map({ code: .[0], context: (.[1] // "") })
        ' < "$ISSUES" > "$MODULE_ISSUES_FILE"
    fi
}

if ! command -v smartctl >/dev/null 2>&1; then
    echo "smartctl is not installed; SMART data was not collected"
    add_issue SMART_TOOL_MISSING "smartctl"
    emit SMART_TOOL_MISSING "smartctl not installed; SMART data unavailable"
    exit 2
fi

# -----------------------------------------------------------------------------
# Device scan
# -----------------------------------------------------------------------------
declare -a DEVICES=()
declare -a TYPES=()

while read -r dev type_field; do
    [ -n "${dev:-}" ] || continue
    DEVICES+=("$dev")
    TYPES+=("${type_field:-}")
done < <(smartctl --scan 2>/dev/null | awk '{print $1, $3}')

if [ "${#DEVICES[@]}" -eq 0 ]; then
    echo "smartctl --scan returned no devices"
    add_issue SMART_SCAN_FAILED "no devices detected"
    emit SMART_SCAN_FAILED "No devices detected by smartctl"
    exit 2
fi

echo "Scanning ${#DEVICES[@]} device(s)"

ALERT_DEVICES=0
NOT_PASSED=0

for i in "${!DEVICES[@]}"; do
    dev="${DEVICES[$i]}"
    type="${TYPES[$i]}"
    opt=()
    [ -n "$type" ] && opt=(-d "$type")

    echo
    echo "=== $dev (${type:-auto}) ==="

    health_out=$(smartctl -H "${opt[@]}" "$dev" 2>&1 || true)
    overall=$(printf '%s\n' "$health_out" \
        | awk -F: '/overall-health|Health Status/ {gsub(/[ \t]/,"",$2); print $2; exit}')
    [ -z "$overall" ] && overall="UNKNOWN"
    echo "  health: $overall"

    alerts=""

    if [ "$type" = "nvme" ]; then
        attr_out=$(smartctl -x "${opt[@]}" "$dev" 2>&1 || true)
        temp=$(printf '%s\n' "$attr_out" \
            | awk -F: '/Composite Temperature|Temperature/ {gsub(/[^0-9]/,"",$2); if($2!=""){print $2; exit}}')
        crit=$(printf '%s\n' "$attr_out" \
            | awk -F: '/Critical Warning/ {gsub(/[ \t]/,"",$2); print $2; exit}')
        mdi=$(printf '%s\n' "$attr_out" \
            | awk -F: '/Media and Data Integrity Errors/ {gsub(/[ \t]/,"",$2); print $2; exit}')
        eil=$(printf '%s\n' "$attr_out" \
            | awk -F: '/Error Information Log Entries/ {gsub(/[ \t]/,"",$2); print $2; exit}')

        [ -n "${crit:-}" ] && [ "$crit" != "0x00" ] && alerts="$alerts critical=$crit"
        [ -n "${mdi:-}" ] && [ "$mdi" != "0" ] && alerts="$alerts media_errors=$mdi"
        [ -n "${eil:-}" ] && [ "$eil" != "0" ] && alerts="$alerts error_log_entries=$eil"
        [ -n "${temp:-}" ] && [ "$temp" -ge "$SMART_TEMP_WARN" ] 2>/dev/null \
            && alerts="$alerts temp=${temp}C"
        echo "  temp: ${temp:-NA}C"
    else
        attr_out=$(smartctl -A "${opt[@]}" "$dev" 2>&1 || true)
        realloc=$(printf '%s\n' "$attr_out" | awk '$2=="Reallocated_Sector_Ct"{print $10; exit}')
        pending=$(printf '%s\n' "$attr_out" | awk '$2=="Current_Pending_Sector"{print $10; exit}')
        offunc=$(printf '%s\n' "$attr_out" | awk '$2=="Offline_Uncorrectable"{print $10; exit}')
        runcor=$(printf '%s\n' "$attr_out" | awk '$2=="Reported_Uncorrectable_Errors"{print $10; exit}')
        ctimeo=$(printf '%s\n' "$attr_out" | awk '$2=="Command_Timeout"{print $10; exit}')
        temp=$(printf '%s\n' "$attr_out" \
            | awk '$2=="Temperature_Celsius"{print $10} $2=="Airflow_Temperature_Cel"{print $10}' \
            | head -n1)

        for pair in "reallocated:${realloc:-0}" "pending:${pending:-0}" \
                    "offline_uncorrectable:${offunc:-0}" \
                    "reported_uncorrectable:${runcor:-0}" \
                    "command_timeout:${ctimeo:-0}"; do
            name="${pair%%:*}"
            value="${pair#*:}"
            if [ -n "$value" ] && [ "$value" -gt 0 ] 2>/dev/null; then
                alerts="$alerts ${name}=${value}"
            fi
        done
        [ -n "${temp:-}" ] && [ "$temp" -ge "$SMART_TEMP_WARN" ] 2>/dev/null \
            && alerts="$alerts temp=${temp}C"

        echo "  realloc=${realloc:-0} pending=${pending:-0} offline_unc=${offunc:-0} temp=${temp:-NA}C"
    fi

    if [ "$overall" != "PASSED" ] && [ "$overall" != "OK" ]; then
        add_issue SMART_HEALTH_NOT_PASSED "$dev health=$overall"
        NOT_PASSED=$((NOT_PASSED + 1))
    fi

    if [ -n "$alerts" ]; then
        echo "  ALERTS:$alerts"
        add_issue SMART_DEVICE_ALERT "$dev$alerts"
        ALERT_DEVICES=$((ALERT_DEVICES + 1))
    fi
done

echo
echo "devices=${#DEVICES[@]} with_alerts=$ALERT_DEVICES not_passed=$NOT_PASSED"

if [ "$NOT_PASSED" -gt 0 ]; then
    emit SMART_HEALTH_NOT_PASSED \
        "$NOT_PASSED device(s) did not report PASSED, $ALERT_DEVICES with attribute alerts"
    exit 2
fi

if [ "$ALERT_DEVICES" -gt 0 ]; then
    emit SMART_DEVICE_ALERT "$ALERT_DEVICES of ${#DEVICES[@]} device(s) reported alerts"
    exit 2
fi

emit "" "All ${#DEVICES[@]} device(s) healthy with no alerts"
exit 0
