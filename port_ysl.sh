#!/usr/bin/env bash
set -euo pipefail

# HyperOS 4 (A17) "Lite" Porting Pipeline for Redmi Y2 / S2 (ysl / Mi8953_4_19)
# Base: Infinity X 4.2 (Android 17) + Snady Kernel 4.19
# Donor: Redmi 17 5G (steppe) OS4.0.6.0.XAVMIXM (Android 17)
# Partition model: mi8953_dynpart (product, system, system_ext, odm, vendor) <= 3753902080 bytes (~3580 MiB)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_ROM=""
DONOR_ROM=""
TARGET_HYPEROS="hyperos4"
FS_TYPE="ext4"
WORK_DIR="${ROOT_DIR}/work"
OUT_DIR="${ROOT_DIR}/out"
DEBLOAT_LIST="${ROOT_DIR}/debloat_list.txt"

# BOARD_MI8953_DYNPART_SIZE from Priyanshu64875/android_device_xiaomi_Mi8953/BoardConfig.mk
DYNPART_MAX_BYTES=3753902080
DYNPART_MAX_MB=3580

usage() {
  echo "Usage: $0 --base <infinity_x_4.2_ysl.zip> --donor <hyperos_4_donor.zip> [--target hyperos4|hyperos3] [--fs erofs|ext4] [--work <dir>] [--out <dir>]"
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) BASE_ROM="$2"; shift 2 ;;
    --donor) DONOR_ROM="$2"; shift 2 ;;
    --target) TARGET_HYPEROS="$2"; shift 2 ;;
    --fs) FS_TYPE="$2"; shift 2 ;;
    --work) WORK_DIR="$2"; shift 2 ;;
    --out) OUT_DIR="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1"; usage ;;
  esac
done

[[ -n "$BASE_ROM" && -n "$DONOR_ROM" ]] || usage
[[ -f "$BASE_ROM" ]] || { echo "ERROR: Base ROM not found: $BASE_ROM"; exit 1; }
[[ -f "$DONOR_ROM" ]] || { echo "ERROR: Donor ROM not found: $DONOR_ROM"; exit 1; }

echo "[1/8] Checking required Linux tools..."
for tool in unzip rsync du mkfs.ext4 mkfs.erofs fsck.erofs python3 brotli file zstd; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "MISSING TOOL: $tool"
    exit 1
  fi
done

echo "[2/8] Preparing workspace directories..."
rm -rf "$WORK_DIR" "$OUT_DIR"
mkdir -p "$WORK_DIR"/{base_raw,base_imgs,donor_raw,donor_imgs,trees,base_vendor} "$OUT_DIR"

echo "[3/8] Extracting base ROM zip (Infinity X 4.2 A17 + Snady Kernel 4.19)..."
unzip -q "$BASE_ROM" -d "$WORK_DIR/base_raw"

if [[ -f "$WORK_DIR/base_raw/payload.bin" ]]; then
  command -v payload-dumper-go >/dev/null 2>&1 || { echo "ERROR: payload-dumper-go missing."; exit 1; }
  echo "  Dumping base payload.bin..."
  payload-dumper-go -o "$WORK_DIR/base_imgs" "$WORK_DIR/base_raw/payload.bin"
else
  cp "$WORK_DIR/base_raw"/*.img "$WORK_DIR/base_imgs/" 2>/dev/null || true
  for br in "$WORK_DIR/base_raw"/*.new.dat.br; do
    [[ -f "$br" ]] || continue
    part="$(basename "$br" .new.dat.br)"
    echo "  Decompressing base ${part}.new.dat.br..."
    brotli -d "$br" -o "$WORK_DIR/base_raw/${part}.new.dat"
    python3 "${ROOT_DIR}/tools/sdat2img.py" \
      "$WORK_DIR/base_raw/${part}.transfer.list" \
      "$WORK_DIR/base_raw/${part}.new.dat" \
      "$WORK_DIR/base_imgs/${part}.img"
  done
  for dat in "$WORK_DIR/base_raw"/*.new.dat; do
    [[ -f "$dat" ]] || continue
    part="$(basename "$dat" .new.dat)"
    [[ -f "$WORK_DIR/base_imgs/${part}.img" ]] && continue
    python3 "${ROOT_DIR}/tools/sdat2img.py" \
      "$WORK_DIR/base_raw/${part}.transfer.list" \
      "$dat" \
      "$WORK_DIR/base_imgs/${part}.img"
  done
fi
rm -rf "$WORK_DIR/base_raw"

# Preserve base hardware partitions (kernel + vendor + odm)
for img in boot.img dtbo.img vendor_boot.img vendor.img odm.img; do
  if [[ -f "$WORK_DIR/base_imgs/$img" ]]; then
    if file -b "$WORK_DIR/base_imgs/$img" 2>/dev/null | grep -qi "sparse"; then
      simg2img "$WORK_DIR/base_imgs/$img" "$OUT_DIR/$img"
    else
      cp "$WORK_DIR/base_imgs/$img" "$OUT_DIR/$img"
    fi
    echo "  Preserved base $img -> $OUT_DIR/$img"
  fi
done

# Extract lightweight WebView from base ROM if available (saves ~350+ MiB vs donor Trichrome)
BASE_WEBVIEW_DIR="$WORK_DIR/base_webview"
mkdir -p "$BASE_WEBVIEW_DIR"
for bpart in product system_ext system; do
  bimg="$WORK_DIR/base_imgs/${bpart}.img"
  [[ -f "$bimg" ]] || continue
  if file -b "$bimg" 2>/dev/null | grep -qi "sparse"; then
    simg2img "$bimg" "${bimg}.raw" && mv "${bimg}.raw" "$bimg"
  fi
  bmnt="$WORK_DIR/mnt_base_${bpart}"
  mkdir -p "$bmnt"
  if mount -o ro,loop "$bimg" "$bmnt" 2>/dev/null; then
    for wv in "$bmnt/app/webview" "$bmnt/product/app/webview" "$bmnt/system/app/webview" "$bmnt/app/WebViewGoogle" "$bmnt/product/app/WebViewGoogle"; do
      if [[ -d "$wv" ]]; then
        wv_mb=$(du -sm "$wv" | awk '{print $1}')
        if [[ "$wv_mb" -lt 220 ]]; then
          rsync -aHAX "$wv/" "$BASE_WEBVIEW_DIR/webview/"
          echo "  Extracted base WebView (${wv_mb} MiB) from ${bpart}.img"
          break
        fi
      fi
    done
    umount "$bmnt"
  fi
  [[ -d "$BASE_WEBVIEW_DIR/webview" ]] && break
done

echo "[4/8] Inspecting base vendor.img compatibility..."
VENDOR_REPORT="$OUT_DIR/vendor_report.txt"
{
  echo "=== ysl (Mi8953_4_19) Base Vendor Inspection ==="
  date -u
} > "$VENDOR_REPORT"

if [[ -f "$OUT_DIR/vendor.img" ]]; then
  V_MNT="$WORK_DIR/mnt_base_vendor"
  mkdir -p "$V_MNT"
  if mount -o ro,loop "$OUT_DIR/vendor.img" "$V_MNT" 2>/dev/null; then
    {
      echo "--- vendor/build.prop ---"
      grep -E 'ro\.vendor\.build\.version|ro\.vndk\.version|ro\.board\.|ro\.product\.vendor' "$V_MNT/build.prop" 2>/dev/null || true
      echo ""
      echo "--- vendor/etc/selinux/plat_sepolicy_vers.txt ---"
      cat "$V_MNT/etc/selinux/plat_sepolicy_vers.txt" 2>/dev/null || echo "(not found)"
      echo ""
      echo "--- vendor/etc/fstab* ---"
      head -n 60 "$V_MNT"/etc/fstab* 2>/dev/null || true
      echo ""
      echo "--- vendor/etc/vintf/manifest.xml ---"
      grep -E '<name>|<version>|<fqname>' "$V_MNT/etc/vintf/manifest.xml" 2>/dev/null || true
    } >> "$VENDOR_REPORT"
    umount "$V_MNT"
  elif file -b "$OUT_DIR/vendor.img" 2>/dev/null | grep -qi "erofs"; then
    fsck.erofs --extract="$WORK_DIR/base_vendor" "$OUT_DIR/vendor.img" >/dev/null 2>&1 || true
    {
      echo "--- vendor/build.prop (EROFS) ---"
      grep -E 'ro\.vendor\.build\.version|ro\.vndk\.version|ro\.board\.|ro\.product\.vendor' "$WORK_DIR/base_vendor/build.prop" 2>/dev/null || true
      echo ""
      echo "--- vendor/etc/selinux/plat_sepolicy_vers.txt ---"
      cat "$WORK_DIR/base_vendor/etc/selinux/plat_sepolicy_vers.txt" 2>/dev/null || echo "(not found)"
    } >> "$VENDOR_REPORT"
  else
    echo "NOTE: Could not mount or extract base vendor.img." >> "$VENDOR_REPORT"
  fi
fi
cat "$VENDOR_REPORT"

echo "[5/8] Extracting donor HyperOS 4 ROM zip..."
unzip -q "$DONOR_ROM" -d "$WORK_DIR/donor_raw"
rm -f "$DONOR_ROM"

if [[ -f "$WORK_DIR/donor_raw/payload.bin" ]]; then
  command -v payload-dumper-go >/dev/null 2>&1 || { echo "ERROR: payload-dumper-go missing."; exit 1; }
  echo "  Dumping donor payload.bin (system, system_ext, product, mi_ext)..."
  payload-dumper-go -p system,system_ext,product,mi_ext -o "$WORK_DIR/donor_imgs" "$WORK_DIR/donor_raw/payload.bin"
elif [[ -f "$WORK_DIR/donor_raw/super.img" ]]; then
  echo "  Unpacking donor super.img..."
  simg2img "$WORK_DIR/donor_raw/super.img" "$WORK_DIR/donor_imgs/super.raw.img" || cp "$WORK_DIR/donor_raw/super.img" "$WORK_DIR/donor_imgs/super.raw.img"
  lpunpack "$WORK_DIR/donor_imgs/super.raw.img" "$WORK_DIR/donor_imgs"
  rm -f "$WORK_DIR/donor_imgs/super.raw.img"
else
  cp "$WORK_DIR/donor_raw"/*.img "$WORK_DIR/donor_imgs/" 2>/dev/null || true
fi
rm -rf "$WORK_DIR/donor_raw"

extract_partition() {
  local img_name="$1"
  local target_dir="$2"
  local img_path="$WORK_DIR/donor_imgs/${img_name}.img"
  [[ -f "$img_path" ]] || return 0
  mkdir -p "$target_dir"

  if file -b "$img_path" 2>/dev/null | grep -qi "sparse"; then
    simg2img "$img_path" "${img_path}.raw"
    mv "${img_path}.raw" "$img_path"
  fi

  local fstype
  fstype="$(file -b "$img_path" 2>/dev/null || true)"
  if echo "$fstype" | grep -qi "erofs"; then
    fsck.erofs --extract="$target_dir" "$img_path" >/dev/null
    echo "  Extracted EROFS: $img_name.img -> $target_dir"
  else
    local mnt="$WORK_DIR/mnt_${img_name}"
    mkdir -p "$mnt"
    mount -o ro,loop "$img_path" "$mnt"
    rsync -aHAX "$mnt/" "$target_dir/"
    umount "$mnt"
    echo "  Extracted EXT4: $img_name.img -> $target_dir"
  fi
  rm -f "$img_path"
}

echo "[6/8] Unpacking donor dynamic partitions (system, system_ext, product, mi_ext)..."
for p in system system_ext product mi_ext; do
  extract_partition "$p" "$WORK_DIR/trees/$p"
done

{
  echo ""
  echo "=== Donor System Compatibility Check ==="
  grep -E 'ro\.system\.build\.version|ro\.build\.version\.sdk|ro\.build\.version\.release|ro\.product\.system' "$WORK_DIR/trees/system/system/build.prop" 2>/dev/null || true
  echo "--- system/etc/selinux/plat_sepolicy_vers.txt ---"
  cat "$WORK_DIR/trees/system/system/etc/selinux/plat_sepolicy_vers.txt" 2>/dev/null || echo "(not found)"
  echo "--- system/etc/selinux/mapping ---"
  ls -1 "$WORK_DIR/trees/system/system/etc/selinux/mapping/" 2>/dev/null || true
} | tee -a "$VENDOR_REPORT"

# Fold mi_ext into product/system since mi8953_dynpart has no mi_ext partition
if [[ -d "$WORK_DIR/trees/mi_ext" ]]; then
  echo "  Merging mi_ext overlays/apps into product & system..."
  if [[ -d "$WORK_DIR/trees/mi_ext/product" ]]; then
    rsync -aHAX "$WORK_DIR/trees/mi_ext/product/" "$WORK_DIR/trees/product/"
  fi
  if [[ -d "$WORK_DIR/trees/mi_ext/system" ]]; then
    rsync -aHAX "$WORK_DIR/trees/mi_ext/system/" "$WORK_DIR/trees/system/system/"
  fi
  rm -rf "$WORK_DIR/trees/mi_ext"
fi

echo "[7/8] Applying aggressive Lite debloat list, safe oat stripping & Mi8953_4_19 props..."
if [[ -f "$DEBLOAT_LIST" ]]; then
  REMOVED_COUNT=0
  while IFS= read -r line; do
    line="${line%%#*}"
    line="$(echo "$line" | xargs)"
    [[ -z "$line" ]] && continue
    for root in \
      "$WORK_DIR/trees/product" \
      "$WORK_DIR/trees/system_ext" \
      "$WORK_DIR/trees/system/system"; do
      # Preserve system/system/fonts (only remove product/fonts etc.)
      if [[ "$line" == "fonts" && "$root" == "$WORK_DIR/trees/system/system" ]]; then
        continue
      fi
      if [[ -e "$root/$line" ]]; then
        rm -rf "$root/$line"
        REMOVED_COUNT=$((REMOVED_COUNT + 1))
        echo "  Removed: $root/$line"
      fi
    done
  done < "$DEBLOAT_LIST"
  echo "  Total debloated entries removed: $REMOVED_COUNT"
fi

# Swap heavy donor WebViewGoogle64 + TrichromeLibrary64 (448 MiB) with base WebView if extracted
if [[ -d "$BASE_WEBVIEW_DIR/webview" && -d "$WORK_DIR/trees/product/app/WebViewGoogle64" ]]; then
  rm -rf "$WORK_DIR/trees/product/app/WebViewGoogle64" "$WORK_DIR/trees/product/app/TrichromeLibrary64"
  rsync -aHAX "$BASE_WEBVIEW_DIR/webview/" "$WORK_DIR/trees/product/app/webview/"
  echo "  Swapped donor WebViewGoogle64+TrichromeLibrary64 with lightweight base WebView"
fi

# Trim extra donor ringtones/alarms/notifications (keep UI sounds) to save ~25 MiB
if [[ -d "$WORK_DIR/trees/product/media/audio/ringtones" ]]; then
  find "$WORK_DIR/trees/product/media/audio/ringtones" -type f | sort | tail -n +4 | xargs -r rm -f
fi
if [[ -d "$WORK_DIR/trees/product/media/audio/notifications" ]]; then
  find "$WORK_DIR/trees/product/media/audio/notifications" -type f | sort | tail -n +4 | xargs -r rm -f
fi

# Safely strip app/*/oat & priv-app/*/oat ONLY when the APK already includes classes.dex
OAT_FREED=0
for tree in "$WORK_DIR/trees/product" "$WORK_DIR/trees/system_ext" "$WORK_DIR/trees/system/system"; do
  for appdir in "$tree"/app/* "$tree"/priv-app/*; do
    [[ -d "$appdir/oat" ]] || continue
    apk="$(find "$appdir" -maxdepth 1 -name '*.apk' | head -n 1 || true)"
    if [[ -n "$apk" ]] && python3 -c 'import sys, zipfile; sys.exit(0 if "classes.dex" in zipfile.ZipFile(sys.argv[1]).namelist() else 1)' "$apk" 2>/dev/null; then
      rm -rf "$appdir/oat"
      OAT_FREED=$((OAT_FREED + 1))
    fi
  done
done
echo "  Safely stripped precompiled oat/ from $OAT_FREED self-contained APKs"

PROP_FILE="$WORK_DIR/trees/system/system/build.prop"
if [[ -f "$PROP_FILE" ]]; then
  cat >> "$PROP_FILE" <<EOF

# --- ysl (Mi8953_4_19 / Snady Kernel) ${TARGET_HYPEROS} Lite Optimizations ---
ro.sf.lcd_density=267
ro.surface_flinger.supports_background_blur=0
persist.sys.miui_blur=0
persist.sys.background_blur_supported=false
persist.sys.advanced_visual_release=0
persist.sys.miui_animator_sched.enable=false
persist.sys.miui.ai_service.enable=false
persist.sys.hyperai.enable=false
persist.sys.purgeable_assets=1
debug.hwui.renderer=skiagl
ro.miui.region=IN
EOF
  echo "  Appended Mi8953_4_19 tweaks to system/build.prop"
fi

echo "[8/8] Repacking dynamic partitions (${FS_TYPE}) & checking mi8953_dynpart 3,580 MiB pool..."
PLAT_FC="$WORK_DIR/trees/system/system/etc/selinux/plat_file_contexts"
SYSEXT_FC="$WORK_DIR/trees/system_ext/etc/selinux/system_ext_file_contexts"
PROD_FC="$WORK_DIR/trees/product/etc/selinux/product_file_contexts"

repack_tree() {
  local part="$1"
  local src="$WORK_DIR/trees/$part"
  local out_img="$OUT_DIR/${part}.img"
  [[ -d "$src" ]] || return 0

  if [[ "$FS_TYPE" == "erofs" ]]; then
    mkfs.erofs -E legacy-compress -zlz4hc,9 "$out_img" "$src" >/dev/null
  else
    local sz_mb inodes alloc_mb
    sz_mb="$(du -sm "$src" | awk '{print $1}')"
    inodes="$(find "$src" | wc -l)"
    alloc_mb=$((sz_mb + sz_mb / 10 + 64))
    echo "  Packing ${part}.img (ext4, tree=${sz_mb} MiB, inodes=${inodes}, staging=${alloc_mb} MiB)..."
    truncate -s "${alloc_mb}M" "$out_img"
    mkfs.ext4 -q -L "$part" -b 4096 -m 0 -N $((inodes + 1024)) -O ^has_journal "$out_img"
    local mnt="$WORK_DIR/mnt_repack_${part}"
    mkdir -p "$mnt"
    mount -o loop "$out_img" "$mnt"
    rsync -aHAX "$src/" "$mnt/"
    local mnt_prefix="/"
    [[ "$part" != "system" ]] && mnt_prefix="/${part}"
    python3 "${ROOT_DIR}/tools/apply_file_contexts.py" "$mnt" "$mnt_prefix" "$PLAT_FC" "$SYSEXT_FC" "$PROD_FC"
    sync
    umount -d "$mnt"
    e2fsck -f -y "$out_img" || true
    resize2fs -M "$out_img"
    echo "  Shrunk ${part}.img -> $(du -m "$out_img" | awk '{print $1}') MiB"
  fi
}

for p in system system_ext product; do
  repack_tree "$p"
done

TOTAL_BYTES=0
{
  echo "=== mi8953_dynpart Partition Size Report ==="
  echo "FS type: ${FS_TYPE}"
  echo "Hard pool limit: ${DYNPART_MAX_BYTES} bytes (${DYNPART_MAX_MB} MiB)"
  echo ""
  for p in system system_ext product vendor odm; do
    if [[ -f "$OUT_DIR/${p}.img" ]]; then
      sz=$(stat -c%s "$OUT_DIR/${p}.img")
      mb=$((sz / 1024 / 1024))
      TOTAL_BYTES=$((TOTAL_BYTES + sz))
      echo "  ${p}.img: ${mb} MiB (${sz} bytes)"
    fi
  done
  echo ""
  echo "Combined total: $((TOTAL_BYTES / 1024 / 1024)) MiB (${TOTAL_BYTES} bytes)"
  echo ""
  echo "--- product/ subdirs >= 15 MiB ---"
  du -m --max-depth=2 "$WORK_DIR/trees/product" 2>/dev/null | awk '$1 >= 15' | sort -nr || true
  echo ""
  echo "--- system_ext/ subdirs >= 15 MiB ---"
  du -m --max-depth=2 "$WORK_DIR/trees/system_ext" 2>/dev/null | awk '$1 >= 15' | sort -nr || true
  echo ""
  echo "--- system/ subdirs >= 15 MiB ---"
  du -m --max-depth=3 "$WORK_DIR/trees/system/system" 2>/dev/null | awk '$1 >= 15' | sort -nr || true
} > "$OUT_DIR/size_report.txt"
cat "$OUT_DIR/size_report.txt"

if [[ "$TOTAL_BYTES" -gt "$DYNPART_MAX_BYTES" ]]; then
  echo "OVER BUDGET: $((TOTAL_BYTES / 1024 / 1024)) MiB > ${DYNPART_MAX_MB} MiB! Trim more entries from debloat_list.txt."
  exit 2
fi

echo "Generating fastbootd flash scripts..."
{
  echo "@echo off"
  echo "echo Reboot device into fastbootd (Recovery -^> Advanced -^> Enter Fastboot) and press any key..."
  echo "pause"
  for p in system system_ext product vendor odm; do
    if [[ -f "$OUT_DIR/${p}.img" ]]; then
      sz=$(stat -c%s "$OUT_DIR/${p}.img")
      echo "fastboot resize-logical-partition ${p} ${sz}"
    fi
  done
  for p in odm vendor system system_ext product boot; do
    if [[ -f "$OUT_DIR/${p}.img" ]]; then
      echo "fastboot flash ${p} ${p}.img"
    fi
  done
  echo "echo If first boot from Infinity X, wipe data (fastboot -w) if encrypted/incompatible."
  echo "pause"
} > "$OUT_DIR/flash_fastbootd.bat"

{
  echo "#!/usr/bin/env bash"
  echo "set -euo pipefail"
  for p in system system_ext product vendor odm; do
    if [[ -f "$OUT_DIR/${p}.img" ]]; then
      sz=$(stat -c%s "$OUT_DIR/${p}.img")
      echo "fastboot resize-logical-partition ${p} ${sz}"
    fi
  done
  for p in odm vendor system system_ext product boot; do
    if [[ -f "$OUT_DIR/${p}.img" ]]; then
      echo "fastboot flash ${p} ${p}.img"
    fi
  done
} > "$OUT_DIR/flash_fastbootd.sh"
chmod +x "$OUT_DIR/flash_fastbootd.sh"

echo "Compressing output images for artifact upload..."
for img in "$OUT_DIR"/*.img; do
  zstd -T0 -3 --rm "$img" -o "${img}.zst"
done
echo "SUCCESS: All mi8953_dynpart images built within ${DYNPART_MAX_MB} MiB budget!"
