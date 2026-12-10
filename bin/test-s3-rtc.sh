#!/usr/bin/env bash
# Test whether Intel MacBook hardware wakes from S3 (deep) via ACPI RTC alarm
# WITH THE LID CLOSED. Inhibits logind lid-switch handling so closing the lid
# does not race with rtcwake, forces S3 (deep) for the test, and temporarily
# unloads Broadcom Wi-Fi/camera modules just like brcmfmac-pre-sleep.service.
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0" >&2
  exit 1
fi

if [[ "${INHIBITED:-0}" != "1" ]]; then
  exec systemd-inhibit --what=handle-lid-switch --who="test-s3-rtc" \
    --why="Testing S3 RTC wakealarm" --mode=block \
    env INHIBITED=1 "$0" "$@"
fi

USE_ACPI="$(cat /sys/module/rtc_cmos/parameters/use_acpi_alarm 2>/dev/null || echo n/a)"
MEM_SLEEP_BEFORE="$(cat /sys/power/mem_sleep 2>/dev/null || echo n/a)"
ORIG_MEM_MODE="$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/power/mem_sleep 2>/dev/null || true)"

HAD_BRCMFMAC=0
HAD_WCC=0
[[ -d /sys/module/brcmfmac ]] && HAD_BRCMFMAC=1
[[ -d /sys/module/brcmfmac_wcc ]] && HAD_WCC=1

cleanup() {
  if [[ -n "${ORIG_MEM_MODE}" && -w /sys/power/mem_sleep ]]; then
    echo "${ORIG_MEM_MODE}" > /sys/power/mem_sleep 2>/dev/null || true
  fi
  if [[ "${HAD_BRCMFMAC}" -eq 1 ]]; then
    modprobe brcmfmac 2>/dev/null || true
  fi
  if [[ "${HAD_WCC}" -eq 1 ]]; then
    modprobe brcmfmac_wcc 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "Before:"
echo "  mem_sleep      = ${MEM_SLEEP_BEFORE}"
echo "  use_acpi_alarm = ${USE_ACPI}"
echo "  ff_rt_clk      = $(cat /sys/firmware/acpi/interrupts/ff_rt_clk 2>/dev/null || echo n/a)"
echo "  rtc wakeup_cnt = $(cat /sys/class/rtc/rtc0/device/power/wakeup_count 2>/dev/null || echo n/a)"

if [[ "${USE_ACPI}" != "Y" ]]; then
  echo "WARNING: rtc_cmos.use_acpi_alarm is '${USE_ACPI}' (expected 'Y')." >&2
  echo "         Add rtc_cmos.use_acpi_alarm=1 to GRUB and reboot for reliable lid-closed RTC wake." >&2
fi

if [[ -w /sys/power/mem_sleep ]] && grep -w deep /sys/power/mem_sleep >/dev/null 2>&1; then
  echo deep > /sys/power/mem_sleep
fi

echo ""
echo ">>> CLOSE THE LID NOW! Entering S3 (deep) in 5 seconds for a 30s RTC alarm..."
echo ">>> Wait ~45 seconds total before opening the lid so we can tell if RTC woke it at 30s."
sleep 5

for m in facetimehd brcmfmac_wcc brcmfmac; do
  modprobe -r "${m}" 2>/dev/null || true
done

T0="$(date +%s)"
rtcwake -m mem -s 30
T1="$(date +%s)"
ELAPSED=$(( T1 - T0 ))

echo ""
echo "Woke up! Elapsed wall-clock seconds: ${ELAPSED}s  (~30s = RTC woke it; 45s+ = lid woke it)"
echo "After:"
echo "  ff_rt_clk      = $(cat /sys/firmware/acpi/interrupts/ff_rt_clk 2>/dev/null || echo n/a)"
echo "  pm_wakeup_irq  = $(cat /sys/power/pm_wakeup_irq 2>/dev/null || echo n/a)"
echo "  rtc wakeup_cnt = $(cat /sys/class/rtc/rtc0/device/power/wakeup_count 2>/dev/null || echo n/a)"
grep -E "rtc_time|alrm_time|alarm_IRQ|alrm_pending" /proc/driver/rtc 2>/dev/null || true
