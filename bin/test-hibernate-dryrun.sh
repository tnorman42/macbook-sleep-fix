#!/usr/bin/env bash
# Safe in-place hibernation dry-run using the Linux kernel's test_resume mode.
# Writes a full hibernation image to the active swap file or partition and
# immediately restores it WITHOUT powering off or changing GRUB.
set -euo pipefail

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run as root: sudo $0 [--swap /swap.img]" >&2
  exit 1
fi

SWAP_TARGET=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --swap|--swapfile)
      [[ $# -ge 2 ]] || { echo "ERROR: $1 requires a path" >&2; exit 2; }
      SWAP_TARGET="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: sudo $0 [--swap PATH]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

SWAP_TYPE=""
if [[ -z "${SWAP_TARGET}" ]]; then
  read -r SWAP_TARGET SWAP_TYPE < <(swapon --show=NAME,TYPE --noheadings | awk '$2=="file" || $2=="partition" {print $1, $2; exit}') || true
else
  SWAP_TYPE="$(swapon --show=NAME,TYPE --noheadings | awk -v t="${SWAP_TARGET}" '$1==t {print $2; exit}')"
fi

if [[ -z "${SWAP_TARGET}" || -z "${SWAP_TYPE}" ]]; then
  echo "ERROR: No active swap file or partition found (pass --swap PATH)." >&2
  exit 1
fi

if [[ "${SWAP_TYPE}" == "partition" ]]; then
  BACKING_DEV="${SWAP_TARGET}"
  DEV_MAJMIN="$(lsblk -dno MAJ:MIN "${BACKING_DEV}" | tr -d '[:space:]')"
  OFFSET="0"
elif [[ "${SWAP_TYPE}" == "file" ]]; then
  RAW_SRC="$(findmnt -no SOURCE -T "${SWAP_TARGET}")"
  # Strip Btrfs subvolume / bind-mount suffix (e.g. /dev/mapper/vg-lv[/subvol])
  BACKING_DEV="${RAW_SRC%%\[*}"
  FSTYPE="$(findmnt -no FSTYPE -T "${SWAP_TARGET}")"
  DEV_MAJMIN="$(lsblk -dno MAJ:MIN "${BACKING_DEV}" | tr -d '[:space:]')"
  if [[ "${FSTYPE}" == "btrfs" ]]; then
    if ! command -v btrfs >/dev/null 2>&1; then
      echo "ERROR: btrfs-progs ('btrfs') required to resolve Btrfs swapfile offset." >&2
      exit 1
    fi
    OFFSET="$(btrfs inspect-internal map-swapfile -r "${SWAP_TARGET}")"
  else
    if ! command -v filefrag >/dev/null 2>&1; then
      echo "ERROR: e2fsprogs ('filefrag') required to resolve swapfile offset." >&2
      exit 1
    fi
    PAGE_SIZE="$(getconf PAGESIZE)"
    OFFSET="$(filefrag "-b${PAGE_SIZE}" -v "${SWAP_TARGET}" \
      | awk -F: '$1 ~ /^[[:space:]]*0$/ { sub(/\.\..*/, "", $3); gsub(/[[:space:]]/, "", $3); print $3; exit }')"
  fi
else
  echo "ERROR: Unsupported swap type '${SWAP_TYPE}' for ${SWAP_TARGET}." >&2
  exit 1
fi

if [[ -z "${DEV_MAJMIN}" || -z "${OFFSET}" || ! "${OFFSET}" =~ ^[0-9]+$ ]]; then
  echo "ERROR: Could not determine MAJ:MIN ('${DEV_MAJMIN}') or resume_offset ('${OFFSET}')." >&2
  exit 1
fi

ORIG_DISK_MODE="$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/power/disk 2>/dev/null || echo shutdown)"
HAD_BRCMFMAC=0
HAD_WCC=0
[[ -d /sys/module/brcmfmac ]] && HAD_BRCMFMAC=1
[[ -d /sys/module/brcmfmac_wcc ]] && HAD_WCC=1

cleanup() {
  if [[ -w /sys/power/disk ]]; then
    echo "${ORIG_DISK_MODE:-shutdown}" > /sys/power/disk 2>/dev/null || true
  fi
  if [[ "${HAD_BRCMFMAC}" -eq 1 ]]; then
    modprobe brcmfmac 2>/dev/null || true
  fi
  if [[ "${HAD_WCC}" -eq 1 ]]; then
    modprobe brcmfmac_wcc 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "Swap target    : ${SWAP_TARGET} (${SWAP_TYPE})"
echo "Backing device : ${BACKING_DEV} (${DEV_MAJMIN})"
echo "Resume offset  : ${OFFSET}"

# Unload Broadcom Wi-Fi/camera cleanly just like brcmfmac-pre-sleep.service
for m in facetimehd brcmfmac_wcc brcmfmac; do
  modprobe -r "${m}" 2>/dev/null || true
done

# Write resume_offset BEFORE resume so the kernel binds the exact extent offset
echo "${OFFSET}" > /sys/power/resume_offset
echo "${DEV_MAJMIN}" > /sys/power/resume
echo test_resume > /sys/power/disk

echo "==> Starting kernel test_resume dry-run (screen will blank briefly and return)..."
sync
echo disk > /sys/power/state

echo "==> test_resume COMPLETED CLEANLY!"
