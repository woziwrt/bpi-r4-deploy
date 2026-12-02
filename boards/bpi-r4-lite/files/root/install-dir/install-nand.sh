#!/bin/sh
# install-nand.sh - BPI-R4 Lite: install OpenWrt to the SPI-NAND
# Run from the SD card system (DIP SW3 = 0000). Writes the BL2 preloader to
# the first 2 MiB and the UBI partition (BL31+U-Boot FIP, U-Boot environment,
# the system) from snand-img.bin. The NAND system is a full system (with
# Wi-Fi) and is also the one that installs eMMC (install-emmc.sh): eMMC and
# the SD card share one controller.

GH_USER="woziwrt"
GH_REPO="bpi-r4-deploy"
GH_TAG="release-lite"
SNAND_NAME="openwrt-mediatek-filogic-bananapi_bpi-r4-lite-snand-img.bin"
SNAND_IMG="/tmp/${SNAND_NAME}"
RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

printf "\n"
printf "=================================================\n"
printf "  BPI-R4 Lite NAND Installer\n"
printf "=================================================\n"
printf "\n"

# Boot medium from the device tree: U-Boot points /chosen/rootdisk at the root
# it booted (rootdisk-sd, -emmc or -spim-nand). /proc/cmdline does not tell:
# it carries ubi.block=0,firmware on every medium.
lite_boot_medium() {
    local c=/sys/firmware/devicetree/base/chosen r m
    r=$(hexdump -v -e '4/1 "%02x"' "$c/rootdisk" 2>/dev/null)
    [ -n "$r" ] || return 0
    for m in sd emmc spim-nand; do
        [ "$(hexdump -v -e '4/1 "%02x"' "$c/rootdisk-$m" 2>/dev/null)" = "$r" ] && { echo "$m"; return 0; }
    done
}

mtd_dev() { awk -v n="\"$1\"" '$4 == n { sub(":", "", $1); print $1 }' /proc/mtd; }

# || 1. Board and boot media ||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 1/6 ] Checking board and boot media...\n"
if [ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" != "bananapi,bpi-r4-lite" ]; then
    printf "\n${RED}ERROR: this is not a BPI-R4 Lite.${NC}\n\n"
    exit 1
fi
if [ "$(lite_boot_medium)" = spim-nand ]; then
    printf "\n${RED}ERROR: You are booted from NAND -- cannot overwrite the running NAND.${NC}\n"
    printf "       Boot from the SD card (SW3 = 0000) and run this again.\n\n"
    exit 1
fi
printf "        OK -- BPI-R4 Lite, not running from NAND\n\n"

# || 2. NAND device |||||||||||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 2/6 ] Checking NAND device...\n"
BL2_MTD=$(mtd_dev BL2)
UBI_MTD=$(mtd_dev ubi)
if [ -z "$BL2_MTD" ] || [ -z "$UBI_MTD" ]; then
    printf "\n${RED}ERROR: NAND partitions BL2/ubi not found in /proc/mtd.${NC}\n"
    printf "       Boot the SD card with SW3 = 0000 (C=0 selects the NAND).\n\n"
    exit 1
fi
printf "        OK -- BL2 = /dev/%s, ubi = /dev/%s\n\n" "$BL2_MTD" "$UBI_MTD"

# || 3. File source |||||||||||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 3/6 ] File source...\n\n"
printf "  [1] Download from GitHub (default)\n"
printf "  [2] Use local file from /tmp (development/testing)\n\n"
printf "  Select [1/2]: "
read USE_LOCAL

SOURCE_IS_LOCAL=0
case "$USE_LOCAL" in
    2)
        SOURCE_IS_LOCAL=1
        if [ ! -f "$SNAND_IMG" ]; then
            printf "\n${RED}ERROR: %s not found!${NC}\n" "$SNAND_IMG"
            printf "       Copy it there first: scp %s root@<router>:/tmp/\n\n" "$SNAND_NAME"
            exit 1
        fi
        printf "\n        OK -- local file (%s)\n\n" "$(du -h "$SNAND_IMG" | cut -f1)"
        ;;
    *)
        printf "\n  Use default release or your own fork?\n"
        printf "  [1] Default (woziwrt/bpi-r4-deploy)\n"
        printf "  [2] My fork (same repo name, different username)\n\n"
        printf "  Select [1/2]: "
        read USE_FORK
        if [ "$USE_FORK" = 2 ]; then
            printf "        Enter your GitHub username: "
            read GH_USER
        fi
        SNAND_URL="https://github.com/${GH_USER}/${GH_REPO}/releases/download/${GH_TAG}/${SNAND_NAME}"
        printf "        URL: %s\n\n" "$SNAND_URL"

        printf "[ 4/6 ] Network check...\n"
        if ! ping -c 1 -W 3 github.com > /dev/null 2>&1; then
            printf "\n${RED}ERROR: No network -- connect the WAN port (or a LAN port to a router) and try again.${NC}\n\n"
            exit 1
        fi
        printf "        OK -- network available\n\n"

        printf "[ 5/6 ] Downloading %s (~125 MB)...\n\n" "$SNAND_NAME"
        if ! wget -O "$SNAND_IMG" "$SNAND_URL" || [ ! -s "$SNAND_IMG" ]; then
            printf "\n${RED}ERROR: Download failed (tag %s).${NC}\n\n" "$GH_TAG"
            rm -f "$SNAND_IMG"
            exit 1
        fi
        printf "\n        OK -- downloaded\n\n"
        ;;
esac

# The image: BL2 in the first 2 MiB, then the UBI partition (sector 2 MiB on)
SIZE=$(wc -c < "$SNAND_IMG")
if [ "$SIZE" -le 2097152 ] || [ "$(dd if="$SNAND_IMG" bs=1 skip=2097152 count=4 2>/dev/null)" != "UBI#" ]; then
    printf "${RED}ERROR: %s is not a Lite snand-img.bin (no UBI at 2 MiB).${NC}\n\n" "$SNAND_IMG"
    exit 1
fi

# || 6. Confirm and write |||||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 6/6 ] Writing image to NAND...\n\n"
printf "${RED}  WARNING: This will ERASE the entire NAND, the board's factory system included.${NC}\n\n"
printf "  Are you sure? Type YES to confirm: "
read CONFIRM
if [ "$CONFIRM" != "YES" ]; then
    printf "\n  Installation cancelled.\n\n"
    [ "$SOURCE_IS_LOCAL" = 0 ] && rm -f "$SNAND_IMG"
    exit 1
fi
printf "\n"

# BL2: four copies, 512 KiB apart, as U-Boot writes it (the boot ROM takes
# the first good one)
dd if="$SNAND_IMG" of=/tmp/lite-bl2.bin bs=512k count=1 2>/dev/null
cat /tmp/lite-bl2.bin /tmp/lite-bl2.bin /tmp/lite-bl2.bin /tmp/lite-bl2.bin > /tmp/lite-bl2x4.bin
rm -f /tmp/lite-bl2.bin

# Keep the board's 'factory' volume (MAC addresses) if the NAND has one
FACTORY_VOL=""
for v in /sys/class/ubi/ubi*_*; do
    [ "$(cat "$v/name" 2>/dev/null)" = factory ] && FACTORY_VOL="/dev/${v##*/}"
done
if [ -n "$FACTORY_VOL" ] && dd if="$FACTORY_VOL" of=/tmp/lite-factory.bin bs=1M count=1 2>/dev/null; then
    printf "        Saved the factory volume (MAC addresses)\n"
else
    rm -f /tmp/lite-factory.bin
fi

# The SD system attaches the NAND UBI too: block-mount mounts its rootfs_data
# and a ubiblock sits on the 'fit' volume. Both keep UBI from detaching.
printf "        Detaching UBI...\n"
for d in /sys/class/ubi/ubi[0-9]*; do
    [ "$(cat "$d/mtd_num" 2>/dev/null)" = "${UBI_MTD#mtd}" ] || continue
    n=${d##*ubi}
    awk -v v="ubi=$n," '$3 == "ubifs" && index($4, v) { print $2 }' /proc/mounts | while read -r m; do umount "$m"; done
    for b in /dev/ubiblock${n}_*; do [ -e "$b" ] && ubiblock -r "/dev/ubi${n}_${b##*_}" > /dev/null 2>&1; done
done
if ! ubidetach -p "/dev/$UBI_MTD" > /dev/null 2>&1 && [ -n "$(grep -l "^${UBI_MTD#mtd}\$" /sys/class/ubi/ubi*/mtd_num 2>/dev/null)" ]; then
    printf "\n${RED}ERROR: cannot detach UBI from /dev/%s (busy). Nothing written; reboot from SD and try again.${NC}\n\n" "$UBI_MTD"
    rm -f /tmp/lite-factory.bin
    exit 1
fi

printf "        Writing BL2...\n"
# OpenWrt's mtd takes the partition name, not mtdN
if ! mtd erase BL2 || ! mtd write /tmp/lite-bl2x4.bin BL2; then
    printf "\n${RED}ERROR: writing BL2 failed.${NC}\n\n"
    rm -f /tmp/lite-bl2x4.bin /tmp/lite-factory.bin
    ubiattach -p "/dev/$UBI_MTD" > /dev/null 2>&1
    exit 1
fi
rm -f /tmp/lite-bl2x4.bin

printf "        Writing UBI (U-Boot, environment, system)...\n"
dd if="$SNAND_IMG" of=/tmp/lite-ubi.img bs=2M skip=1 2>/dev/null
[ "$SOURCE_IS_LOCAL" = 0 ] && rm -f "$SNAND_IMG"
if ! ubiformat "/dev/$UBI_MTD" -y -f /tmp/lite-ubi.img; then
    printf "\n${RED}ERROR: ubiformat failed.${NC}\n\n"
    rm -f /tmp/lite-ubi.img
    exit 1
fi
rm -f /tmp/lite-ubi.img

if [ -s /tmp/lite-factory.bin ]; then
    ubiattach -p "/dev/$UBI_MTD" > /dev/null 2>&1
    UBI_NUM=$(for d in /sys/class/ubi/ubi[0-9]*; do [ "$(cat "$d/mtd_num" 2>/dev/null)" = "${UBI_MTD#mtd}" ] && echo "${d##*ubi}"; done)
    if [ -n "$UBI_NUM" ] && ubimkvol "/dev/ubi$UBI_NUM" -N factory -s 1MiB > /dev/null; then
        for v in /sys/class/ubi/ubi${UBI_NUM}_*; do
            [ "$(cat "$v/name" 2>/dev/null)" = factory ] && ubiupdatevol "/dev/${v##*/}" /tmp/lite-factory.bin
        done
        printf "        OK -- factory volume (MAC addresses) restored\n"
    else
        printf "        INFO: factory volume not restored; the first boot creates a new one\n"
    fi
    rm -f /tmp/lite-factory.bin
fi
sync
printf "        OK -- NAND written\n\n"

printf "${GREEN}=================================================${NC}\n"
printf "${GREEN}  NAND installation complete!${NC}\n"
printf "${GREEN}=================================================${NC}\n\n"
printf "  Next steps:\n"
printf "  1. Power off the board\n"
printf "  2. Set SW3 to 1001 (NAND boot; the SD card is then ignored)\n"
printf "  3. Power on. Without a saved 'factory' UBI volume the first boot\n"
printf "     creates one with new MAC addresses (random, then fixed).\n"
printf "  4. To install eMMC: /root/install-dir/install-emmc.sh\n\n"
