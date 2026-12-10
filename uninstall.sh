#!/usr/bin/env bash
# Uninstall macbook-sleep-fix hooks and systemd units.
set -euo pipefail

PURGE=0

usage() {
  cat <<'EOF'
Usage: sudo ./uninstall.sh [--purge]

Options:
  --purge     Also remove user-created /etc/macbook-sleep-fix.conf.
  -h, --help  Show this help message and exit.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge)
      PURGE=1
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

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

for unit in \
  macbook-suspend-fix.service \
  brcmfmac-pre-sleep.service \
  brcmfmac-post-sleep.service \
  macbook-sth-wakealarm.service; do
  systemctl disable "${unit}" 2>/dev/null || true
done
systemctl stop macbook-suspend-fix.service 2>/dev/null || true

had_dracut=0
had_logind=0
[[ -e /etc/dracut.conf.d/10-macbook-resume.conf ]] && had_dracut=1
[[ -e /etc/systemd/logind.conf.d/10-lid-suspend-then-hibernate.conf ]] && had_logind=1

rm -f \
  /usr/local/sbin/macbook-suspend-fix.sh \
  /usr/local/sbin/arm-sth-wakealarm.sh \
  /usr/lib/systemd/system-sleep/macbook-suspend-fix \
  /etc/udev/rules.d/99-apple-nvme-no-d3cold.rules \
  /etc/dracut.conf.d/10-macbook-resume.conf \
  /etc/systemd/system/macbook-suspend-fix.service \
  /etc/systemd/system/brcmfmac-pre-sleep.service \
  /etc/systemd/system/brcmfmac-post-sleep.service \
  /etc/systemd/system/macbook-sth-wakealarm.service \
  /etc/systemd/sleep.conf.d/10-macbook-sleep.conf \
  /etc/systemd/logind.conf.d/10-lid-suspend-then-hibernate.conf

if [[ "${PURGE}" -eq 1 ]]; then
  rm -f /etc/macbook-sleep-fix.conf
elif [[ -e /etc/macbook-sleep-fix.conf ]]; then
  echo "Note: Preserved user config /etc/macbook-sleep-fix.conf (pass --purge to remove)."
fi

if [[ -w /sys/class/rtc/rtc0/wakealarm ]]; then
  echo 0 > /sys/class/rtc/rtc0/wakealarm 2>/dev/null || true
fi

udevadm control --reload-rules 2>/dev/null || true
systemctl daemon-reload
if [[ "${had_logind}" -eq 1 ]]; then
  systemctl reload systemd-logind 2>/dev/null \
    || echo "Note: reboot for systemd-logind lid-switch defaults to take effect."
fi

if [[ "${had_dracut}" -eq 1 ]] && command -v dracut >/dev/null 2>&1; then
  echo "==> Rebuilding dracut initramfs after removing resume drop-in..."
  dracut --force --kver "$(uname -r)"
fi

echo "Removed macbook-sleep-fix."
echo "If you added resume= / resume_offset= / rtc_cmos.use_acpi_alarm=1 to GRUB, remove them, run update-grub, and reboot."
