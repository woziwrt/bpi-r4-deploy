#!/bin/sh
# Run from the openwrt directory, after the MTK autobuild prepare step.
#
# MTK's Wi-Fi stack (mt76, mac80211, hostapd, iw, wifi-scripts) lives in
# github.com/mediatek/softmac_* and follows the branch mp4.3-6.12, with no
# source hash. A branch moves, so two builds a day apart would get different
# drivers: each source is pinned to the commit in pins.conf.
#
# Since MTK feed 343661b5 (2026-12-01, "Change wifi bsp to feeds") the sources
# are OpenWrt feeds softmac_<name> (autobuild hook wifi_src_add_feeds writes
# them into feeds.conf.default as "url;mp4.3-6.12"), and the package Makefiles
# copy the feed checkout instead of downloading a tarball (MTK_WIFI_FEED). The
# pin therefore goes into feeds.conf.default as "url^commit", and the feeds
# are fetched again at that commit. Before 343661b5 the pin was written into
# the package Makefiles (PKG_SOURCE_VERSION); that path is gone.
: "${SOFTMAC_MT76:?set in pins.conf}"
: "${SOFTMAC_MAC80211:?set in pins.conf}"
: "${SOFTMAC_HOSTAPD:?set in pins.conf}"
: "${SOFTMAC_IW:?set in pins.conf}"
: "${SOFTMAC_WIFI_SCRIPTS:?set in pins.conf}"

conf=feeds.conf.default
feeds="softmac_mt76 softmac_mac80211 softmac_hostapd softmac_iw softmac_wifi_scripts"

softmac_die() { echo "softmac-pin: $*" >&2; exit 1; }

commit_of() {
	case $1 in
	softmac_mt76) echo "$SOFTMAC_MT76" ;;
	softmac_mac80211) echo "$SOFTMAC_MAC80211" ;;
	softmac_hostapd) echo "$SOFTMAC_HOSTAPD" ;;
	softmac_iw) echo "$SOFTMAC_IW" ;;
	softmac_wifi_scripts) echo "$SOFTMAC_WIFI_SCRIPTS" ;;
	esac
}

for f in $feeds; do
	c=$(commit_of "$f")
	grep -q "^src-git $f https://github.com/mediatek/softmac_" "$conf" ||
		softmac_die "$conf has no feed $f - did the MTK autobuild change again?"
	sed -i "s|^\(src-git $f [^;^ ]*\)[;^].*|\1^$c|" "$conf"
	grep -q "^src-git $f .*\^$c$" "$conf" || softmac_die "could not pin $f in $conf"
	# a fresh checkout: an existing feed directory would stay on the branch head
	rm -rf "feeds/$f" "feeds/$f.index" "feeds/$f.targetindex" "feeds/$f.tmp"
done

# GitHub drops a large clone now and then ("HTTP/2 stream was not closed
# cleanly: CANCEL"): start over, up to three times.
n=0
# shellcheck disable=SC2086
until ./scripts/feeds update $feeds >/dev/null; do
	n=$((n + 1))
	[ $n -lt 3 ] || softmac_die "feeds update failed three times"
	echo "softmac-pin: feeds update failed, trying again in $((n * 30)) s" >&2
	for f in $feeds; do
		rm -rf "feeds/$f" "feeds/$f.index" "feeds/$f.targetindex" "feeds/$f.tmp"
	done
	sleep $((n * 30))
done

for f in $feeds; do
	c=$(commit_of "$f")
	have=$(git -C "feeds/$f" rev-parse HEAD 2>/dev/null)
	[ "$have" = "$c" ] || softmac_die "feeds/$f is at ${have:-nothing}, pins.conf says $c"
	# the package Makefiles must take this checkout, not a download
	grep -rqs "feeds/$f\$" package/kernel/mt76/Makefile package/kernel/mac80211/Makefile \
		package/network/services/hostapd/Makefile package/network/utils/iw/Makefile \
		package/network/config/wifi-scripts/Makefile ||
		softmac_die "no package Makefile takes feeds/$f (MTK_WIFI_FEED) - did the MTK autobuild change again?"
done
echo ">>> softmac feeds pinned: mt76 $(echo "$SOFTMAC_MT76" | cut -c1-8), mac80211 $(echo "$SOFTMAC_MAC80211" | cut -c1-8)," \
	"hostapd $(echo "$SOFTMAC_HOSTAPD" | cut -c1-8), iw $(echo "$SOFTMAC_IW" | cut -c1-8)," \
	"wifi-scripts $(echo "$SOFTMAC_WIFI_SCRIPTS" | cut -c1-8)"
