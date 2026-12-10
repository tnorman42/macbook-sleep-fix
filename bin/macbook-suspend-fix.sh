#!/usr/bin/env bash
# /usr/local/sbin/macbook-suspend-fix.sh
# Intel MacBook S3 suspend reliability and backpack-wakeup protection:
#   1. Select true ACPI S3 (deep) in /sys/power/mem_sleep when supported
#      (helps both systemd < 256 without MemorySleepMode= and direct rtcwake).
#   2. Disable PCIe D3cold on Apple NVMe controllers (vendor 0x106b, class
#      0x010802) and their parent PCIe root ports so the SSD resumes cleanly.
#   3. Disable spurious ACPI wakeup triggers (USB, Wi-Fi, camera, SPI input),
#      leaving lid open (LID0) and power button able to wake S3.
#   4. Allow PCIe runtime power management on the Broadcom FaceTime HD camera
#      (14e4:1570) when facetimehd is not loaded.
#
# Optional configuration: /etc/macbook-sleep-fix.conf
#   WAKEUP_DISABLE="XHC1 ARPT RP09 RP10 SPIT"
set -euo pipefail

WAKEUP_DISABLE="XHC1 ARPT RP09 RP10 SPIT"
if [[ -r /etc/macbook-sleep-fix.conf ]]; then
  # shellcheck disable=SC1091
  . /etc/macbook-sleep-fix.conf
fi

# 1. Prefer ACPI S3 (deep) sleep
if [[ -r /sys/power/mem_sleep && -w /sys/power/mem_sleep ]]; then
  if grep -w deep /sys/power/mem_sleep >/dev/null 2>&1 \
    && ! grep -F '[deep]' /sys/power/mem_sleep >/dev/null 2>&1; then
    echo deep > /sys/power/mem_sleep 2>/dev/null || true
  fi
fi

# 2. Disable PCIe D3cold on Apple NVMe and its parent PCIe root port
for dev in /sys/bus/pci/devices/*; do
  [[ -r "${dev}/vendor" && -r "${dev}/class" ]] || continue
  vendor="$(cat "${dev}/vendor" 2>/dev/null || true)"
  class="$(cat "${dev}/class" 2>/dev/null || true)"
  if [[ "${vendor,,}" == "0x106b" && "${class,,}" == "0x010802" ]]; then
    if [[ -w "${dev}/d3cold_allowed" ]]; then
      echo 0 > "${dev}/d3cold_allowed" 2>/dev/null || true
    fi
    real_dev="$(readlink -f "${dev}" 2>/dev/null || true)"
    if [[ -n "${real_dev}" ]]; then
      parent="$(dirname "${real_dev}")"
      if [[ -w "${parent}/d3cold_allowed" ]]; then
        echo 0 > "${parent}/d3cold_allowed" 2>/dev/null || true
      fi
    fi
  fi
done

# 3. Disable spurious ACPI wakeup sources (keep LID0 enabled)
if [[ -r /proc/acpi/wakeup && -w /proc/acpi/wakeup ]]; then
  read -r -a wakeup_devs <<< "${WAKEUP_DISABLE:-}"
  for wdev in "${wakeup_devs[@]}"; do
    if awk -v d="${wdev}" '$1 == d && $3 == "*enabled" { f=1; exit } END { exit !f }' /proc/acpi/wakeup; then
      echo "${wdev}" > /proc/acpi/wakeup 2>/dev/null || true
    fi
  done
fi

# 4. Allow PCIe runtime PM on Broadcom FaceTime HD (14e4:1570) when unloaded
if [[ ! -d /sys/module/facetimehd ]]; then
  for dev in /sys/bus/pci/devices/*; do
    [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
    vendor="$(cat "${dev}/vendor" 2>/dev/null || true)"
    device="$(cat "${dev}/device" 2>/dev/null || true)"
    if [[ "${vendor,,}" == "0x14e4" && "${device,,}" == "0x1570" ]]; then
      if [[ -w "${dev}/power/control" ]]; then
        echo auto > "${dev}/power/control" 2>/dev/null || true
      fi
    fi
  done
fi
