#!/usr/bin/env bash
# Install Intel MacBook S3 deep-sleep fixes (default) and optionally
# suspend-then-hibernate (macOS-style SafeSleep) hooks.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
WITH_HIBERNATE=0
DELAY="2h"
DELAY_SET=0
REBUILD_INITRAMFS=1

usage() {
  cat <<'EOF'
Usage: sudo ./install.sh [--s3-only | --with-hibernate] [--delay 2h] [--no-initramfs]

Options:
  --s3-only         Install S3 deep-sleep fixes only (default; safe before swap/GRUB resume setup).
                    If upgrading/downgrading from --with-hibernate, removes hibernate-only hooks.
  --with-hibernate  Also install suspend-then-hibernate (SafeSleep), ACPI RTC wakealarm,
                    logind lid-switch config, and dracut resume drop-in.
  --delay DURATION  HibernateDelaySec for --with-hibernate (default: 2h; e.g. 30min, 2h, "1h 30min").
  --no-initramfs    Skip regenerating initramfs after installing/removing dracut drop-in.
  -h, --help        Show this help message and exit.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --s3-only)
      WITH_HIBERNATE=0
      shift
      ;;
    --with-hibernate)
      WITH_HIBERNATE=1
      shift
      ;;
    --delay)
      [[ $# -ge 2 ]] || { echo "ERROR: --delay requires a value (e.g. 2h, 30min)" >&2; exit 2; }
      DELAY="$2"
      DELAY_SET=1
      shift 2
      ;;
    --no-initramfs)
      REBUILD_INITRAMFS=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

validate_delay() {
  local raw="$1"
  if [[ "${raw}" == *$'\n'* || "${raw}" == *$'\r'* ]]; then
    echo "ERROR: --delay must be a single line." >&2
    return 1
  fi
  if ! [[ "${raw}" =~ ^(infinity|[0-9]+([[:space:]]*[a-zA-Z]+)?([[:space:]]+[0-9]+[[:space:]]*[a-zA-Z]+)*)$ ]]; then
    echo "ERROR: Invalid --delay '${raw}'. Examples: 30min, 2h, '1h 30min', 7200s." >&2
    return 1
  fi
  if command -v systemd-analyze >/dev/null 2>&1; then
    if ! systemd-analyze timespan "${raw}" >/dev/null 2>&1; then
      echo "ERROR: systemd-analyze rejected --delay '${raw}'." >&2
      return 1
    fi
  fi
}

if [[ "${DELAY_SET}" -eq 1 && "${WITH_HIBERNATE}" -eq 0 ]]; then
  echo "Warning: --delay is ignored without --with-hibernate." >&2
fi
if [[ "${WITH_HIBERNATE}" -eq 1 ]]; then
  validate_delay "${DELAY}" || exit 2
fi

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

echo "==> 1. Installing S3 deep-sleep & wakeup cleanup hooks..."
install -Dm755 -o root -g root "${SCRIPT_DIR}/bin/macbook-suspend-fix.sh" \
  /usr/local/sbin/macbook-suspend-fix.sh
install -Dm644 -o root -g root "${SCRIPT_DIR}/config/udev-99-apple-nvme-no-d3cold.rules" \
  /etc/udev/rules.d/99-apple-nvme-no-d3cold.rules
install -Dm644 -o root -g root "${SCRIPT_DIR}/config/macbook-suspend-fix.service" \
  /etc/systemd/system/macbook-suspend-fix.service
install -Dm755 -o root -g root "${SCRIPT_DIR}/config/system-sleep-macbook-suspend-fix" \
  /usr/lib/systemd/system-sleep/macbook-suspend-fix
install -Dm644 -o root -g root "${SCRIPT_DIR}/config/brcmfmac-pre-sleep.service" \
  /etc/systemd/system/brcmfmac-pre-sleep.service
install -Dm644 -o root -g root "${SCRIPT_DIR}/config/brcmfmac-post-sleep.service" \
  /etc/systemd/system/brcmfmac-post-sleep.service

dracut_changed=0
logind_changed=0

if [[ "${WITH_HIBERNATE}" -eq 1 ]]; then
  echo "==> 2. Installing suspend-then-hibernate (HibernateDelaySec=${DELAY})..."
  install -Dm755 -o root -g root "${SCRIPT_DIR}/bin/arm-sth-wakealarm.sh" \
    /usr/local/sbin/arm-sth-wakealarm.sh
  install -Dm644 -o root -g root "${SCRIPT_DIR}/config/macbook-sth-wakealarm.service" \
    /etc/systemd/system/macbook-sth-wakealarm.service
  install -Dm644 -o root -g root "${SCRIPT_DIR}/config/logind-10-lid-suspend-then-hibernate.conf" \
    /etc/systemd/logind.conf.d/10-lid-suspend-then-hibernate.conf
  logind_changed=1

  tmp_sleep="$(mktemp)"
  trap 'rm -f "${tmp_sleep}"' EXIT
  grep -v '^HibernateDelaySec=' "${SCRIPT_DIR}/config/sleep-10-macbook-hibernate.conf" > "${tmp_sleep}"
  printf 'HibernateDelaySec=%s\n' "${DELAY}" >> "${tmp_sleep}"
  install -Dm644 -o root -g root "${tmp_sleep}" /etc/systemd/sleep.conf.d/10-macbook-sleep.conf

  if command -v dracut >/dev/null 2>&1; then
    install -Dm644 -o root -g root "${SCRIPT_DIR}/config/dracut-10-macbook-resume.conf" \
      /etc/dracut.conf.d/10-macbook-resume.conf
    dracut_changed=1
  else
    echo "  Note: dracut not found; ensure your initramfs generator includes resume + i915 + 99-apple-nvme-no-d3cold.rules."
  fi
else
  echo "==> 2. Configuring MemorySleepMode=deep (S3 only)..."
  install -Dm644 -o root -g root "${SCRIPT_DIR}/config/sleep-10-macbook-s3.conf" \
    /etc/systemd/sleep.conf.d/10-macbook-sleep.conf

  # Clean up any hibernate-only artifacts left by an earlier --with-hibernate install
  systemctl disable macbook-sth-wakealarm.service 2>/dev/null || true
  [[ -e /etc/systemd/logind.conf.d/10-lid-suspend-then-hibernate.conf ]] && logind_changed=1
  [[ -e /etc/dracut.conf.d/10-macbook-resume.conf ]] && dracut_changed=1
  rm -f \
    /usr/local/sbin/arm-sth-wakealarm.sh \
    /etc/systemd/system/macbook-sth-wakealarm.service \
    /etc/systemd/logind.conf.d/10-lid-suspend-then-hibernate.conf \
    /etc/dracut.conf.d/10-macbook-resume.conf
fi

if [[ "${dracut_changed}" -eq 1 && "${REBUILD_INITRAMFS}" -eq 1 ]] && command -v dracut >/dev/null 2>&1; then
  echo "==> 3. Rebuilding dracut initramfs for $(uname -r)..."
  dracut --force --kver "$(uname -r)"
fi

echo "==> 4. Enabling systemd units and applying live fixes..."
udevadm control --reload-rules 2>/dev/null || true
systemctl daemon-reload
systemctl enable macbook-suspend-fix.service brcmfmac-pre-sleep.service brcmfmac-post-sleep.service
if [[ "${WITH_HIBERNATE}" -eq 1 ]]; then
  systemctl enable macbook-sth-wakealarm.service
fi
if [[ "${logind_changed}" -eq 1 ]]; then
  systemctl reload systemd-logind 2>/dev/null \
    || echo "  Note: reboot for systemd-logind lid-switch changes to take effect."
fi
/usr/local/sbin/macbook-suspend-fix.sh

echo "==> Done!"
if [[ "${WITH_HIBERNATE}" -eq 1 ]]; then
  echo "Reminder: ensure your GRUB kernel cmdline includes resume=, resume_offset= (for swapfile),"
  echo "and rtc_cmos.use_acpi_alarm=1, run update-grub and reboot, then verify with:"
  echo "  sudo ./bin/test-s3-rtc.sh && sudo ./bin/test-hibernate-dryrun.sh"
fi
