# HyperOS 4 "Lite" Port Workspace for Redmi Y2 / S2 (`ysl` / `Mi8953_4_19`)

Targets a **trimmed (Lite) HyperOS 4 (Android 17)** port built for your **`Mi8953_4_19` (`Snady Kernel` 4.19 + retrofitted dynamic partitions)** layout from [`Priyanshu64875/android_device_xiaomi_Mi8953`](https://github.com/Priyanshu64875/android_device_xiaomi_Mi8953) and [`Priyanshu64875/kernel-ysl4.19`](https://github.com/Priyanshu64875/kernel-ysl4.19).

## Verified `Mi8953_4_19` Partition & Hardware Specs

| Property | Value (from `BoardConfig.mk` / `fstab_4_19.qcom`) |
| --- | --- |
| Codename / Device | `ysl` (`Mi8953_4_19`, Redmi Y2 / S2) |
| Kernel | **Snady Kernel 4.19** (`boot.img` from Infinity X 4.2 / `kernel-ysl4.19`) |
| Density | `267` (`TARGET_SCREEN_DENSITY := 267`) |
| Partition Layout | **Retrofitted Dynamic (`mi8953_dynpart`)** across `cust` (512 MiB) + `system` (3,072 MiB) |
| Total `mi8953_dynpart` Cap | **`3,753,902,080` bytes (~3,580 MiB)** shared across `system` + `system_ext` + `product` + `odm` + `vendor` |
| Supported Filesystems | `ext4` and `erofs` (both present in `fstab_4_19.qcom`; `erofs` saves ~30% space) |
| Donor | **Redmi 17 5G (`steppe`)** — `OS4.0.6.0.XAVMIXM` (HyperOS 4, Android 17, Qualcomm, HD+) |

## Key Porting Rules for `mi8953_dynpart`

1. Keep **`system`**, **`system_ext`**, and **`product`** as **separate logical partitions** (matching `SSI_PARTITIONS := product system system_ext` in `BoardConfig.mk`), alongside base **`vendor`** and **`odm`**.
2. Merge donor **`mi_ext`** contents into `product`/`system` (since `mi_ext` is not in `BOARD_MI8953_DYNPART_PARTITION_LIST` or `fstab_4_19.qcom`).
3. Keep `base` (`Infinity X 4.2`) **`boot.img` (`Snady Kernel`)**, **`vendor.img`**, **`odm.img`**, and **`dtbo.img`** intact.
4. Keep the **combined size** of `system + system_ext + product + odm + vendor` under **3,580 MiB** (`3,753,902,080` bytes).

## Running via GitHub Actions

Open **Actions → Port HyperOS 4 Lite for ysl → Run workflow** with:
- `base_rom_url`: Direct URL to your **Infinity X 4.2 (`ysl`)** ROM zip
- `donor_rom_url`: Pre-filled with verified `bn.d.miui.com` **Redmi 17 5G (`steppe`) `OS4.0.6.0.XAVMIXM`**
- `fs_type`: `erofs` (recommended for space, if `Snady Kernel` enables `CONFIG_EROFS_FS`) or `ext4`
