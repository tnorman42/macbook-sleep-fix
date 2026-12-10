# macbook-sleep-fix

> `tnorman42` (Tim Norman) is a 50-something-year-old curmudgeon of a software engineer (founder, ex-Google, blah blah blah) who is enjoying pushing his AI agents to their limits. This repo is co-developed with Google Antigravity (Gemini) and reviewed by Tim.

S3 deep-sleep (~0.85%/hr drain) and macOS-style `suspend-then-hibernate` (SafeSleep) fixes for Intel MacBooks running Linux.

## What This Fixes

Out of the box on Linux, pre-T2 Intel MacBooks suffer from four separate sleep/hibernate failure modes:

1. **NVMe resume hangs:** Allowing PCIe `D3cold` on the Apple NVMe controller (`106b`, class `010802`) and its root port can prevent the SSD from waking after S3 or hibernate resume.
2. **Spurious backpack wakeups & high drain:** ACPI wakeup triggers (`XHC1`, `ARPT`, `RP09`, `RP10`, `SPIT`) wake the laptop unexpectedly, and `s2idle` drains far faster than true ACPI S3 (`deep`).
3. **Broadcom Wi-Fi/camera stale state on resume:** Leaving `brcmfmac` (or `facetimehd`) loaded across hibernation/sleep causes resume hangs or dead Wi-Fi. Unloading cleanly before `sleep.target` and reloading `brcmfmac` strictly **after** `systemd-sleep` completes (never mid-way between S3 and Hibernate, and intentionally leaving `facetimehd` unloaded in runtime PM `auto` to save battery) avoids frozen-usermodehelper races.
4. **Lid-closed `suspend-then-hibernate` never waking to hibernate:** Systemd's default `alarmtimer` does not reliably wake Intel MacBook S3 with the lid closed. Programming `/sys/class/rtc/rtc0/wakealarm` directly (with `rtc_cmos.use_acpi_alarm=1`) wakes S3 cleanly via ACPI `ff_rt_clk`, writes the hibernation image, and powers off cleanly via `HibernateMode=shutdown` (0% battery drain, LUKS locked).

## Hardware Applicability

- **Tested on:** Apple `MacBook10,1` (2017 12-inch MacBook), Ubuntu 26.04.1 LTS, Linux `7.0.0`, LUKS + LVM encrypted swapfile, `dracut`.
- **Expected to apply to:** `MacBook8,1`, `MacBook9,1`, `MacBook10,1`, and other pre-T2 Intel MacBooks (`MacBookPro13,x`/`14,x`; Broadcom/ACPI/RTC fixes also apply to `MacBookAir6,x`/`7,x`). PCI devices (Apple NVMe + FaceTime HD) are discovered dynamically by PCI vendor/class/device ID rather than hardcoded bus addresses. *Only `MacBook10,1` has been directly tested so far.*

## Install

### Option A: S3 Deep Sleep Only (Default — Safe Without Hibernation Setup)

```bash
git clone https://github.com/tnorman42/macbook-sleep-fix.git
cd macbook-sleep-fix
sudo ./install.sh
```

Installs:
- Dynamic Apple NVMe `d3cold_allowed=0` udev rule + boot/post-resume script
- ACPI S3 (`deep`) selection (both via `MemorySleepMode=deep` for systemd 256+ and `/sys/power/mem_sleep` for older systemd)
- Spurious ACPI wakeup cleanup (`XHC1 ARPT RP09 RP10 SPIT` disabled; `LID0` preserved — override via `/etc/macbook-sleep-fix.conf`)
- Broadcom `brcmfmac` (and `facetimehd`) pre/post-sleep systemd units

### Option B: Full S3 + Encrypted `suspend-then-hibernate` (SafeSleep)

**Prerequisites before enabling `--with-hibernate`:**
1. **Secure Boot / kernel lockdown:** Standard Linux hibernation requires Secure Boot disabled (kernel lockdown blocks `/sys/power/state` `disk` writes).
2. **Swap file or swap partition** at least as large as RAM (e.g., 10 GB `/swap.img` for 8 GB RAM, or 18 GB `/swap.img` for 16 GB RAM on an encrypted LUKS root).
3. **GRUB kernel command line** configured with (then run `sudo update-grub` and **reboot** before testing):
   - `resume=UUID=<fs-uuid>` — for a swap file on LUKS+LVM, use the **backing root filesystem UUID** (`findmnt -no UUID -T /swap.img`), not the raw LUKS partition UUID; for a swap partition, use its swap UUID.
   - `resume_offset=<offset>` — required for swap files:
     - **ext4 / xfs:** `sudo filefrag -b$(getconf PAGESIZE) -v /swap.img | awk -F: '$1 ~ /^[[:space:]]*0$/ {sub(/\.\..*/,"",$3); gsub(/[[:space:]]/,"",$3); print $3; exit}'`
     - **Btrfs:** `sudo btrfs inspect-internal map-swapfile -r /swap.img`
   - `rtc_cmos.use_acpi_alarm=1`

Then install with `--with-hibernate` (default delay `2h`, customizable via `--delay`):

```bash
sudo ./install.sh --with-hibernate --delay 2h
```

## Verification Scripts

Run after updating GRUB and rebooting:

- **Test lid-closed ACPI RTC wakeup from S3 (30 s):**
  ```bash
  sudo ./bin/test-s3-rtc.sh
  ```
- **Safe in-place hibernation dry-run (`test_resume`, no power-off or GRUB changes):**
  ```bash
  sudo ./bin/test-hibernate-dryrun.sh
  ```

## Customization

To change which ACPI wakeup triggers are disabled, create `/etc/macbook-sleep-fix.conf`:

```sh
WAKEUP_DISABLE="XHC1 ARPT RP09 RP10 SPIT"
```

Check your machine's ACPI wakeup table with `cat /proc/acpi/wakeup`.

## Uninstall

```bash
sudo ./uninstall.sh
```

Pass `--purge` to also remove `/etc/macbook-sleep-fix.conf`. Remove any GRUB `resume=`/`resume_offset=`/`rtc_cmos.use_acpi_alarm=1` flags, run `sudo update-grub`, and reboot to restore defaults.

## License

Dedicated to the public domain under **CC0 1.0 Universal** ([LICENSE](LICENSE)). No rights reserved; no attribution required.
