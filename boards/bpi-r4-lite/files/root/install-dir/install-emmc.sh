#!/bin/sh
# install-emmc.sh - BPI-R4 Lite: install OpenWrt to eMMC
# Run from the NAND system with SW3 = 1001 (NAND boot, the shared SD/eMMC
# controller on eMMC). Writes emmc-img.bin (GPT, BL31+U-Boot FIP, system),
# grows 'production' to the whole eMMC and puts BL2 into the boot partition.

EMMC_DEV="/dev/mmcblk0"
EMMC_BOOT="/dev/mmcblk0boot0"
GH_USER="woziwrt"
GH_REPO="bpi-r4-deploy"
GH_TAG="release-lite"
EMMC_NAME="openwrt-mediatek-filogic-bananapi_bpi-r4-lite-emmc-img.bin"
EMMC_IMG="/tmp/${EMMC_NAME}"
RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

printf "\n"
printf "=================================================\n"
printf "  BPI-R4 Lite eMMC Installer\n"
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

# || 1. Board and boot media ||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 1/7 ] Checking board and boot media...\n"
if [ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" != "bananapi,bpi-r4-lite" ]; then
    printf "\n${RED}ERROR: this is not a BPI-R4 Lite.${NC}\n\n"
    exit 1
fi
if [ "$(lite_boot_medium)" != spim-nand ]; then
    printf "\n${RED}ERROR: Must be run from the NAND system (SW3 = 1001)!${NC}\n\n"
    exit 1
fi
printf "        OK -- running from NAND\n\n"

# || 2. eMMC device ||||||||||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 2/7 ] Checking eMMC device...\n"
if [ ! -b "$EMMC_DEV" ] || [ ! -b "$EMMC_BOOT" ]; then
    printf "\n${RED}ERROR: eMMC not found (%s / %s).${NC}\n" "$EMMC_DEV" "$EMMC_BOOT"
    printf "       Set SW3-D = 1 (SW3 = 1001): with D = 0 the controller is on the SD card.\n\n"
    exit 1
fi
printf "        OK -- found %s (eMMC confirmed via %s)\n\n" "$EMMC_DEV" "$EMMC_BOOT"

# || 3. File source |||||||||||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 3/7 ] File source...\n\n"
printf "  [1] Download from GitHub (default)\n"
printf "  [2] Use local file from /tmp (development/testing)\n\n"
printf "  Select [1/2]: "
read USE_LOCAL

case "$USE_LOCAL" in
    2)
        if [ ! -f "$EMMC_IMG" ]; then
            printf "\n${RED}ERROR: %s not found!${NC}\n" "$EMMC_IMG"
            printf "       Copy it there first: scp %s root@<router>:/tmp/\n\n" "$EMMC_NAME"
            exit 1
        fi
        printf "\n        OK -- local file\n\n"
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
        EMMC_IMG_URL="https://github.com/${GH_USER}/${GH_REPO}/releases/download/${GH_TAG}/${EMMC_NAME}"
        printf "        URL: %s\n\n" "$EMMC_IMG_URL"

        printf "[ 4/7 ] Network check...\n"
        if ! ping -c 1 -W 3 github.com > /dev/null 2>&1; then
            printf "\n${RED}ERROR: No network -- connect the WAN port and try again.${NC}\n\n"
            exit 1
        fi
        printf "        OK -- network available\n\n"

        printf "[ 5/7 ] Downloading %s (~190 MB)...\n\n" "$EMMC_NAME"
        if ! wget -O "$EMMC_IMG" "$EMMC_IMG_URL" || [ ! -s "$EMMC_IMG" ]; then
            printf "\n${RED}ERROR: Download failed (tag %s).${NC}\n\n" "$GH_TAG"
            rm -f "$EMMC_IMG"
            exit 1
        fi
        printf "\n        OK -- downloaded\n\n"
        ;;
esac

# || 6. Confirm and write ||||||||||||||||||||||||||||||||||||||||||||||||||||

printf "[ 6/7 ] Writing image...\n\n"
printf "${RED}  WARNING: This will ERASE ALL DATA on %s.${NC}\n\n" "$EMMC_DEV"
printf "  Are you sure? Type YES to confirm: "
read CONFIRM
if [ "$CONFIRM" != "YES" ]; then
    printf "\n  Installation cancelled.\n\n"
    rm -f "$EMMC_IMG"
    exit 1
fi

printf "\n        Wiping the start of the disk (stale GPT)...\n"
sgdisk --zap-all "$EMMC_DEV" > /dev/null 2>&1 || true
dd if=/dev/zero of="$EMMC_DEV" bs=1M count=100 conv=fsync 2>/dev/null
sync
printf "        Writing image to %s...\n" "$EMMC_DEV"
if ! dd if="$EMMC_IMG" of="$EMMC_DEV" bs=1M conv=fsync; then
    printf "\n${RED}ERROR: dd failed.${NC}\n\n"
    rm -f "$EMMC_IMG"
    exit 1
fi
sync
printf "        OK -- image written\n\n"

# The image is small, so its backup GPT sits at the image end: move it to the
# real end of the eMMC, then grow 'production' (the f2fs overlay fills it on
# the first boot).
printf "        Expanding production to fill eMMC...\n"
sgdisk -e "$EMMC_DEV" > /dev/null 2>&1
PNUM=$(sgdisk -p "$EMMC_DEV" 2>/dev/null | awk '$NF=="production"{print $1}')
parted -s "$EMMC_DEV" resizepart "$PNUM" 100%
partprobe "$EMMC_DEV" 2>/dev/null
printf "        OK -- production fills eMMC\n\n"

# BL2 is at 17 KiB in the image (sector 34, < 256 KiB); the boot ROM reads it
# from the eMMC boot partition
printf "        Writing BL2 to boot partition...\n"
echo 0 > /sys/block/mmcblk0boot0/force_ro
dd if="$EMMC_IMG" of="$EMMC_BOOT" bs=512 skip=34 count=512 conv=fsync 2>/dev/null
sync
printf "        OK -- BL2 written\n\n"

# || 7. Boot partition + cleanup |||||||||||||||||||||||||||||||||||||||||||||

printf "[ 7/7 ] Finalizing...\n"
mmc bootpart enable 1 1 "$EMMC_DEV"
rm -f "$EMMC_IMG"
printf "        OK -- eMMC boot partition set\n\n"

printf "${GREEN}=================================================${NC}\n"
printf "${GREEN}  eMMC installation complete!${NC}\n"
printf "${GREEN}=================================================${NC}\n\n"
printf "  Next steps:\n"
printf "  1. Power off the board\n"
printf "  2. Set SW3 to 1101 (eMMC boot)\n"
printf "  3. Power on\n\n"
