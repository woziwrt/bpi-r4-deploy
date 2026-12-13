OpenWrt SDK (latest)

OpenWrt SDK for mediatek/filogic (aarch64_cortex-a53) — compile custom packages for this firmware without building the whole tree.

Covers all BPI-R4 variants including Pro 8X (same target/arch). Userspace packages only; kernel modules need a kernel-matched SDK.

```
tar xf openwrt-sdk-*.tar.zst && cd openwrt-sdk-*
./scripts/feeds update -a && ./scripts/feeds install <pkg>
make package/<pkg>/compile V=s
```

Commit: @COMMIT@@NOTE@
