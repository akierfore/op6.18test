#!/bin/bash
# config_gki.sh <kernel src> <out dir> [make args...]: gki_defconfig plus what the OP13 port needs.
set -e
C=$(cd "$1" && pwd); O=$2; shift 2
mkdir -p "$O"; O=$(cd "$O" && pwd)
M="make -C $C O=$O ARCH=arm64 LLVM=1 LLVM_IAS=1 $*"
$M gki_defconfig > "$O/../gki-config.log" 2>&1
# kernel-own modules the stock second stage loads that gki_defconfig lacks (as the reference;
# STM_PROTO_BASIC left out: it needs STM, which is a vendor module here)
# the kernel's name: 6.18.<n>$KNAME (no "-4k", no git hash: scripts/env.sh passes LOCALVERSION= so
# setlocalversion appends nothing)
KNAME=-android17-0-gc22205f6c5bc-ab20261209-4k
GKI_MODS="MTD MTD_BLKDEVS MTD_BLOCK MTD_OOPS MTD_BLOCK2MTD MTD_OF_PARTS QCOM_PMIC_GLINK
	  UCSI_PMIC_GLINK USB_EHSET_TEST_FIXTURE IR_SPI IIO_BUFFER_CB
	  TLS PTP_1588_CLOCK_KVM DRM_LONTIUM_LT9611UXC COMMON_CLK_SCMI"
# (clk-scmi: the kernel's own, stock loads it from vendor_dlkm and coresight's atclk is an SCMI
# clock -- the SoC repo's copy does not build for 6.18, without it coresight defers for ever, test-40)
# (atmel_mxt_ts and goodix_ts: the phone's are Qualcomm's touch-drivers techpack ones, build_vendor.sh)
# and the ones only a selector reaches: snd-soc-hdmi-codec (the LT9611UXC bridge above) -- y or m.
# Not usb_f_rndis: with the gadget configfs built in it can only be built in too, and Qualcomm's
# usb_f_gsi (USB, adb) exports the same rndis_* functions -- modpost refused it and with it the whole
# SoC build (run 45217710500). usb_f_gsi's RNDIS is the one this phone uses.
GKI_SELECTED="SND_SOC_HDMI_CODEC"
args=""
for c in $GKI_MODS; do args="$args -m $c"; done
# STATIC_USERMODEHELPER off: the reference's batch module loader is a usermode helper.
# MEMCG_V1: ColorOS mounts the v1 memory cgroup (test-45: "cgroup: Unknown subsys name 'memory'"),
# as the stock 6.6 kernel offers it; 6.18 has it behind its own option, off in gki_defconfig.
# Debug info and BTF as gki_defconfig and the stock kernel have them (DWARF5, zstd-compressed,
# DEBUG_INFO_BTF): BPF programs and tools read the kernel's types from /sys/kernel/btf/vmlinux.
# Symbol CRCs from DWARF (gendwarfksyms), as gki_defconfig has them: Rust needs it with MODVERSIONS
# (init/Kconfig), and with Rust go ashmem -- Android's, in Rust since 6.12 -- and the Rust binder
# module; genksyms here had turned all three off (olddefconfig, silently). SHA-256 module
# signatures: hosts with a strict crypto policy (RHEL 9) refuse to make SHA-1 ones.
# KernelSU is not built in (scripts/build_ksu_lkm.sh builds the official one as a module).
# NoMount built in (tools/prep_common.sh), and tmpfs with extended attributes and ACLs: KernelSU's
# meta modules build their overlays on tmpfs (both off in gki_defconfig and on the stock kernel).
# CMDLINE_EXTEND: gki_defconfig's own command line (kvm-arm.mode=protected, bootconfig, ...) plus
# OnePlus 13 runtime flags stay built into Image (so both fastboot flash boot-full.img and
# AnyKernel3 zip work), with the bootloader's arguments appended after it.
# HWMON and CORESIGHT off, PID_IN_CONTEXTIDR on, as 6.18.32's gki_defconfig had them and the
# stock 6.6 kernel does: the hardware-monitoring core and Qualcomm's CoreSight drivers are SoC
# modules here (hwmon.ko, coresight*.ko: the phone's vendor_dlkm list loads them, scripts/soc_fix.py
# builds hwmon.c). android17-6.18-lts' gki_defconfig builds HWMON in and the kernel's CoreSight as
# modules: duplicate exports for the SoC's hwmon and two coresight.ko.
# Netfilter features GKI leaves out (walunt236/op13_kernel_6.18, 03d5bc4), built in; none acts until a
# rule uses it: TTL / hop-limit rewriting (carriers that tell tethered traffic by its TTL), "-m
# addrtype" (transparent proxies, firewall scripts), IPv6 NAT and MASQUERADE (IPv6 tethering and
# forwarding; IPv4's is in GKI), ipset with "-m set" (one set instead of thousands of rules)
NF_SW="IP_NF_TARGET_TTL IP6_NF_TARGET_HL NETFILTER_XT_MATCH_ADDRTYPE IP6_NF_NAT IP6_NF_TARGET_MASQUERADE IP_SET IP_SET_HASH_IP IP_SET_HASH_NET IP_SET_HASH_IPPORT IP_SET_HASH_NETPORT IP_SET_LIST_SET NETFILTER_XT_SET"
OP13_BUILTIN_CMDLINE="console=ttynull stack_depot_disable=on cgroup_disable=pressure kasan.stacktrace=off kvm-arm.mode=protected bootconfig op13_modload_tolerate=1 driver_async_probe=synaptics_tcm_spi,synaptics_tcm_hbp oplus_bsp_synaptics_tcm2.async_probe=1 msm_drm.k618_bl_level=1433 printk.devkmsg=ratelimit loglevel=3 log_buf_len=16M sysctl.kernel.panic_on_oops=0 panic=5 android_arch_task_struct_size=1024 sched_proxy_exec=0 sysctl.kernel.sched_schedstats=0 erofs.reserved_pages=64 restrict_cma_redirect=false sysctl.kernel.sched_util_clamp_min_rt_default=0 fw_devlink=on thp_anon=16K:always sysctl.vm.watermark_scale_factor=50 sysctl.vm.vfs_cache_pressure=60 sysctl.vm.dirty_ratio=20 sysctl.vm.dirty_background_ratio=5 sysctl.vm.dirty_expire_centisecs=1500 sysctl.vm.dirty_writeback_centisecs=500 sysctl.vm.compaction_proactiveness=0 sysctl.net.ipv4.tcp_slow_start_after_idle=0 sysctl.net.ipv4.tcp_fastopen=3 sysctl.net.ipv4.tcp_notsent_lowat=131072"

KSU_IMPL=${OP13_KSU_IMPL:-official}
if [ "$KSU_IMPL" = "bakasu" ]; then
	# BakaSU LKM：CONFIG_KSU=m，tracepoint hook 是 m 模式唯一支持的钩子。
	# BakaSU 的 Kconfig 里 KSU_MANUAL_HOOK 写了 `depends on KSU != m`，
	# 所以 m 模式下必须禁用 KSU_MANUAL_HOOK，只能启用 KSU_TRACEPOINT_HOOK。
	KSU_SW="-e CONFIG_KSU=m -e CONFIG_KSU_TRACEPOINT_HOOK=y -d CONFIG_KSU_MANUAL_HOOK"

	# 自定义版本标识：复用工作流的 version_tag，默认 cctv18。
	# KSU_FULL_NAME_FORMAT 是 BakaSU 的 Kconfig 字符串选项，控制管理器“版本”页显示，
	# 不影响驱动版本码或 UAPI。占位符：
	#   %TAG_NAME%    = 最近 tag 名
	#   %COMMIT_SHA%  = Git HEAD 短 SHA
	#   %REPO_NAME%   = 项目名
	#   %BRANCH_NAME% = 当前分支名
	#   %KSU_VERSION% = KSU 版本码
	# 默认格式 "%TAG_NAME%-%COMMIT_SHA%"，这里追加 @<version_tag>。
	KSU_VERSION_TAG=${OP13_KSU_VERSION_TAG:-cctv18}
	KSU_SW="$KSU_SW --set-str CONFIG_KSU_FULL_NAME_FORMAT %TAG_NAME%-%COMMIT_SHA%@${KSU_VERSION_TAG}"

	# 可选：如果不需要 BakaSU 的多管理器检测，显式关闭（Kconfig 默认 y）
	# KSU_SW="$KSU_SW -d CONFIG_KSU_MULTI_MANAGER_SUPPORT"
else
	# 官方 KernelSU：独立 LKM 构建（scripts/build_ksu_lkm.sh），不在这里配置 KSU
	KSU_SW=""
fi

$C/scripts/config --file "$O/.config" $args -d STATIC_USERMODEHELPER \
	-e DEBUG_INFO_BTF -e MODULE_ALLOW_BTF_MISMATCH -e MEMCG_V1 \
	-e RUST -e GENDWARFKSYMS -e ANDROID_BINDER_IPC -e ANDROID_BINDERFS -d ANDROID_BINDER_IPC_RUST \
	-d MODULE_SIG_SHA1 -e MODULE_SIG_SHA256 --set-val LOG_BUF_SHIFT 18 \
	-d HWMON -d CORESIGHT -e PID_IN_CONTEXTIDR \
	-e RD_ZSTD -e INITRAMFS_COMPRESSION_ZSTD \
	-e JOYSTICK_XPAD_FF -e JOYSTICK_XPAD_LEDS -e HID_PID \
	-e LOGITECH_FF -e LOGIRUMBLEPAD2_FF -e HID_BETOP_FF -e STEAM_FF -e HID_GOOGLE_STADIA_FF \
	-e TMPFS_XATTR -e TMPFS_POSIX_ACL \
	-e KSU_SUSFS \
	-e KSU_SUSFS_HAS_MAGIC_MOUNT \
	-e KSU_SUSFS_SUS_PATH \
	-e KSU_SUSFS_SUS_MOUNT \
	-e KSU_SUSFS_AUTO_ADD_SUS_KSU_DEFAULT_MOUNT \
	-e KSU_SUSFS_AUTO_ADD_SUS_BIND_MOUNT \
	-e KSU_SUSFS_SUS_KSTAT \
	-e KSU_SUSFS_TRY_UMOUNT \
	-e KSU_SUSFS_AUTO_ADD_TRY_UMOUNT_FOR_BIND_MOUNT \
	-e KSU_SUSFS_SPOOF_UNAME \
	-e KSU_SUSFS_ENABLE_LOG \
	-e KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
	-e KSU_SUSFS_OPEN_REDIRECT \
	-e KSU_SUSFS_SUS_MAP \
	-d KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
	-e BBG \
	$(printf -- '-e %s ' $NF_SW) \
	$KSU_SW \
	-e CMDLINE_EXTEND --set-str CMDLINE "$OP13_BUILTIN_CMDLINE" \
	--set-str LOCALVERSION "$KNAME" -d LOCALVERSION_AUTO
# The performance tuning's configuration (perf/gki.conf, OP13_PERF=1, the default): module BTF off
# among it, so MODULE_ALLOW_BTF_MISMATCH is not checked then
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PERF=${OP13_PERF:-1}
PERF_SW=
[ "$PERF" = 1 ] && PERF_SW=$(grep -vE '^[[:space:]]*(#|$)' "$ROOT/perf/gki.conf" | tr '\n' ' ')
[ -n "$PERF_SW" ] && $C/scripts/config --file "$O/.config" $PERF_SW
if [ -f "$ROOT/patches/memcomp/gki.conf" ] && [ -f "$C/mm/memcomp.c" ]; then
	MC_SW=$(grep -vE '^[[:space:]]*(#|$)' "$ROOT/patches/memcomp/gki.conf" | tr '\n' ' ')
	[ -n "$MC_SW" ] && $C/scripts/config --file "$O/.config" $MC_SW
fi
$M olddefconfig >> "$O/../gki-config.log" 2>&1
CHECK="MEMCG_V1 RUST ASHMEM ANDROID_BINDER_IPC ANDROID_BINDERFS GENDWARFKSYMS DEBUG_INFO_DWARF5 DEBUG_INFO_BTF MODULE_ALLOW_BTF_MISMATCH MODULE_SIG_SHA256 CMDLINE_EXTEND JOYSTICK_XPAD_FF HID_PID TMPFS_XATTR TMPFS_POSIX_ACL $NF_SW"
[ "$PERF" = 1 ] && CHECK=$(echo " $CHECK " | sed -e 's/ MODULE_ALLOW_BTF_MISMATCH / /')
[ "$PERF" = 1 ] && grep -qx -- '-d GENDWARFKSYMS' "$ROOT/perf/gki.conf" && \
	CHECK=$(echo " $CHECK " | sed -e 's/ GENDWARFKSYMS / /')
for c in $CHECK; do
	grep -q "^CONFIG_$c=y" "$O/.config" || { echo "config_gki: CONFIG_$c did not take"; exit 1; }
done
# BakaSU 模式：确认 CONFIG_KSU=m 和 tracepoint hook 生效，且 manual hook 被禁用
if [ "$KSU_IMPL" = "bakasu" ]; then
	grep -q '^CONFIG_KSU=m$' "$O/.config" \
		|| { echo "config_gki: BakaSU: CONFIG_KSU=m did not take: $(grep -E '^(# )?CONFIG_KSU[= ]' "$O/.config" || echo "not in .config")"; exit 1; }
	grep -q '^CONFIG_KSU_TRACEPOINT_HOOK=y$' "$O/.config" \
		|| { echo "config_gki: BakaSU: CONFIG_KSU_TRACEPOINT_HOOK=y did not take"; exit 1; }
	grep -q '^# CONFIG_KSU_MANUAL_HOOK is not set$' "$O/.config" \
		|| { echo "config_gki: BakaSU: CONFIG_KSU_MANUAL_HOOK still on (m 模式禁止)"; exit 1; }
	echo "config_gki: BakaSU LKM ok (CONFIG_KSU=m, tracepoint hook, name format: $(grep '^CONFIG_KSU_FULL_NAME_FORMAT=' "$O/.config" || echo default))"
fi
if [ "$PERF" = 1 ]; then
	# every switch that did not take, then stop (skip ZRAM_* when MEMCOMP disables ZRAM)
	bad=$(grep -vE '^[[:space:]]*(#|$)' "$ROOT/perf/gki.conf" | while read -r op name val; do
		if grep -q '^CONFIG_MEMCOMP=y' "$O/.config" && [[ "$name" == ZRAM* ]]; then
			continue
		fi
		case "$op" in
		-e) grep -q "^CONFIG_$name=y" "$O/.config" ;;
		-d) ! grep -qE "^CONFIG_$name=[ym]" "$O/.config" ;;
		--set-val) grep -qx "CONFIG_$name=$val" "$O/.config" ;;
		--set-str) grep -qx "CONFIG_$name=\"$val\"" "$O/.config" ;;
		esac || echo "$op $name $val ($(grep -E "^(# )?CONFIG_$name[= ]" "$O/.config" || echo "not in .config"))"
	done)
	[ -z "$bad" ] || { echo "config_gki: perf/gki.conf: did not take:"; echo "$bad"; exit 1; }
fi
grep -q '^CONFIG_CMDLINE=".*kvm-arm.mode=protected.*bootconfig' "$O/.config" \
	|| { echo "config_gki: gki_defconfig's command line is gone: $(grep '^CONFIG_CMDLINE=' "$O/.config")"; exit 1; }
for c in $GKI_MODS; do
	grep -q "^CONFIG_$c=m" "$O/.config" || { echo "config_gki: CONFIG_$c did not take"; exit 1; }
done
for c in $GKI_SELECTED; do
	grep -qE "^CONFIG_$c=[ym]" "$O/.config" || { echo "config_gki: CONFIG_$c did not take"; exit 1; }
done
grep -q '^# CONFIG_STATIC_USERMODEHELPER is not set' "$O/.config" || { echo "config_gki: STATIC_USERMODEHELPER still on"; exit 1; }
for c in HWMON CORESIGHT; do
	grep -q "^# CONFIG_$c is not set" "$O/.config" || { echo "config_gki: CONFIG_$c still on"; exit 1; }
done
grep -q '^CONFIG_PID_IN_CONTEXTIDR=y' "$O/.config" || { echo "config_gki: CONFIG_PID_IN_CONTEXTIDR did not take"; exit 1; }
echo "config_gki: ok ($(grep '^CONFIG_MODULE_SIG_HASH' "$O/.config")$([ "$PERF" = 1 ] && echo ", perf/gki.conf: $(grep -cvE '^[[:space:]]*(#|$)' "$ROOT/perf/gki.conf") switches"))"
