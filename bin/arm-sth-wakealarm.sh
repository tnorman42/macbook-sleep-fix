#!/usr/bin/env bash
# /usr/local/sbin/arm-sth-wakealarm.sh
# Explicitly program /sys/class/rtc/rtc0/wakealarm before suspend-then-hibernate.
# On Intel MacBooks with rtc_cmos.use_acpi_alarm=1, direct rtc0 wakealarm wakes
# S3 cleanly via ACPI ff_rt_clk STS even with the lid closed, whereas systemd's
# alarmtimer alone does not reliably wake the hardware.
set -euo pipefail

ALARM="/sys/class/rtc/rtc0/wakealarm"
if [[ ! -w "${ALARM}" ]]; then
  exit 0
fi

read_hibernate_delay() {
  local raw=""
  if command -v systemd-analyze >/dev/null 2>&1; then
    raw="$(systemd-analyze cat-config systemd/sleep.conf 2>/dev/null \
      | awk -F= '
          /^[[:space:]]*[#;]/ { next }
          /^[[:space:]]*HibernateDelaySec[[:space:]]*=/ {
            sub(/^[[:space:]]*/, "", $2)
            sub(/[[:space:]]*$/, "", $2)
            val = $2
          }
          END { print val }
        ')"
  else
    local conf line val
    for conf in /usr/lib/systemd/sleep.conf /usr/lib/systemd/sleep.conf.d/*.conf \
                /run/systemd/sleep.conf /run/systemd/sleep.conf.d/*.conf \
                /etc/systemd/sleep.conf /etc/systemd/sleep.conf.d/*.conf; do
      [[ -r "${conf}" ]] || continue
      while IFS= read -r line; do
        [[ "${line}" =~ ^[[:space:]]*[#\;] ]] && continue
        if [[ "${line}" =~ ^[[:space:]]*HibernateDelaySec[[:space:]]*=(.*)$ ]]; then
          val="${BASH_REMATCH[1]}"
          val="${val#"${val%%[![:space:]]*}"}"
          val="${val%"${val##*[![:space:]]}"}"
          raw="${val}"
        fi
      done < "${conf}"
    done
  fi
  printf '%s\n' "${raw:-2h}"
}

RAW="$(read_hibernate_delay)"
if [[ "${RAW,,}" == "infinity" ]]; then
  exit 0
fi

DELAY=""
if command -v systemd-analyze >/dev/null 2>&1; then
  ts_out="$(LC_ALL=C systemd-analyze timespan "${RAW}" 2>/dev/null || true)"
  if printf '%s\n' "${ts_out}" | grep -E '^[[:space:]]*Human:[[:space:]]*infinity$' >/dev/null; then
    exit 0
  fi
  us="$(printf '%s\n' "${ts_out}" | awk '/s:[[:space:]]*[0-9]+$/ { print $2; exit }')"
  if [[ -n "${us}" && "${us}" =~ ^[0-9]+$ ]]; then
    DELAY=$(( (10#${us} + 999999) / 1000000 ))
  fi
fi

if [[ -z "${DELAY}" ]]; then
  compact="${RAW//[[:space:]]/}"
  case "${compact}" in
    *min) num="${compact%min}"; mult=60 ;;
    *m)   num="${compact%m}";   mult=60 ;;
    *h)   num="${compact%h}";   mult=3600 ;;
    *s)   num="${compact%s}";   mult=1 ;;
    *)    num="${compact}";     mult=1 ;;
  esac
  if [[ "${num}" =~ ^[0-9]+$ ]]; then
    DELAY=$(( 10#${num} * mult ))
  else
    echo "arm-sth-wakealarm: unsupported HibernateDelaySec='${RAW}', falling back to 7200s" >&2
    DELAY=7200
  fi
fi

# Add 5s cushion so systemd-sleep sees elapsed >= HibernateDelaySec upon wake
TARGET=$(( $(date +%s) + DELAY + 5 ))
echo 0 > "${ALARM}"
echo "${TARGET}" > "${ALARM}"
