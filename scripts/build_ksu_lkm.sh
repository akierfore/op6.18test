#!/bin/bash
# build_ksu_lkm.sh: Build KernelSU or BakaSU as a loadable module (LKM) against this kernel's tree.
# Supports two implementations, selectable via OP13_KSU_IMPL (default: official).
# - official: tiann/KernelSU (src/KernelSU-LKM)
# - bakasu:   Baka-SU/BakaSU   (src/BakaSU-LKM)
set -e
. "$(dirname "$0")/env.sh"

KSU_IMPL=${OP13_KSU_IMPL:-official}
if [ "$KSU_IMPL" = "bakasu" ]; then
	KSU_SRC_DIR=$ROOT/src/BakaSU-LKM
	KSU_DIR=$KSU_SRC_DIR/kernel
	# BakaSU 的 Kbuild 同样使用 kernel/ 子目录
else
	KSU_SRC_DIR=$ROOT/src/KernelSU-LKM
	KSU_DIR=$KSU_SRC_DIR/kernel
fi

OUT_DIR=$ROOT/out/ksu-lkm
KO=$OUT_DIR/android17-6.18_kernelsu.ko

[ -f "$KSU_DIR/Kbuild" ] || { echo "build_ksu_lkm: $KSU_DIR missing (scripts/fetch.sh)"; exit 1; }
[ -f "$O/vmlinux" ] && [ -f "$O/Module.symvers" ] || { echo "build_ksu_lkm: build the kernel first (scripts/build_gki.sh)"; exit 1; }
rm -rf "$OUT_DIR" && mkdir -p "$OUT_DIR"

# the UAPI headers, for KernelSU's preinit runner (both official and BakaSU need them)
[ -f "$O/usr/include/linux/unistd.h" ] || "${KMAKE[@]}" headers_install INSTALL_HDR_PATH="$O/usr" > "$OUT_DIR/headers.log" 2>&1

# 清理上次的构建产物
"${KMAKE[@]}" M="$KSU_DIR" CONFIG_KSU=m clean > /dev/null 2>&1 || true

# 构建参数：BakaSU 需要显式指定 tracepoint hook，并禁用 manual hook（Kconfig 依赖限制）
if [ "$KSU_IMPL" = "bakasu" ]; then
	KSU_EXTRA_CONFIG="CONFIG_KSU_TRACEPOINT_HOOK=y"
	# CONFIG_KSU_MANUAL_HOOK 在 m 模式下会被 Kconfig 自动禁用，无需显式 -d
else
	KSU_EXTRA_CONFIG=""
fi

# pass 1: 编译所有目标文件，生成模块链接命令
"${KMAKE[@]}" M="$KSU_DIR" CONFIG_KSU=m $KSU_EXTRA_CONFIG KBUILD_MODPOST_WARN=1 -j"$J" modules > "$OUT_DIR/build.log" 2>&1 || {
	grep -E ': (fatal )?error: |\*\*\* ' "$OUT_DIR/build.log" | head -30
	echo "build_ksu_lkm: FAILED"
	exit 1
}

# pass 2: 针对空 Module.symvers 再次链接，使 __versions 为空（LKM 加载需要）
# 官方 KernelSU 和 BakaSU 的 LKM 构建都遵循此模式：由 ksuinit 在内存中自行解析符号
cp -a "$O/Module.symvers" "$OUT_DIR/Module.symvers.bak"
trap 'mv -f "$OUT_DIR/Module.symvers.bak" "$O/Module.symvers"' EXIT
: > "$O/Module.symvers"
rm -f "$KSU_DIR/kernelsu.mod.c" "$KSU_DIR/kernelsu.mod.o" "$KSU_DIR/kernelsu.ko"
"${KMAKE[@]}" M="$KSU_DIR" CONFIG_KSU=m $KSU_EXTRA_CONFIG KBUILD_MODPOST_WARN=1 -j"$J" modules > "$OUT_DIR/modpost.log" 2>&1 || true
mv -f "$OUT_DIR/Module.symvers.bak" "$O/Module.symvers"
trap - EXIT

[ -f "$KSU_DIR/kernelsu.mod.c" ] || { tail -20 "$OUT_DIR/modpost.log"; echo "build_ksu_lkm: no kernelsu.mod.c"; exit 1; }

# 6.18 的 extended modversions 在空 Module.symvers 下会留下无效的 ____version_ext_names[] 定义
sed -i 's/^;$/{};/' "$KSU_DIR/kernelsu.mod.c"

# 手动执行 mod.o 和 .ko 的最终链接
(
	cd "$KSU_DIR"
	eval "$(sed -n 's/^savedcmd_kernelsu\.mod\.o := //p' .kernelsu.mod.o.cmd)"
	eval "$(sed -n 's/^savedcmd_kernelsu\.ko := //p' .kernelsu.ko.cmd)"
)

# 符号检查：官方 KernelSU 和 BakaSU 都提供 tools/check_symbol.c
CHECK_SRC="$KSU_DIR/tools/check_symbol.c"
if [ ! -f "$CHECK_SRC" ]; then
	echo "build_ksu_lkm: warning: $CHECK_SRC not found, skipping symbol check"
else
	# 当 Full LTO 使 CONFIG_MODVERSIONS=n 时，modpost 不生成 __versions 段，需调整检查逻辑
	if ! grep -q '^CONFIG_MODVERSIONS=y$' "$O/.config"; then
		sed -e 's/if (!ko_version_sec) {/if (0 \&\& !ko_version_sec) {/' \
			-e 's/if (ko_version_sec->sh_size != 0) {/if (ko_version_sec \&\& ko_version_sec->sh_size != 0) {/' \
			"$CHECK_SRC" > "$OUT_DIR/check_symbol.c"
		CHECK_SRC="$OUT_DIR/check_symbol.c"
	fi
	clang "$CHECK_SRC" -o "$OUT_DIR/check_symbol"
	"$OUT_DIR/check_symbol" "$KSU_DIR/kernelsu.ko" "$O/vmlinux"
fi

# 剥离调试信息并输出最终产物
llvm-strip --strip-debug -o "$KO" "$KSU_DIR/kernelsu.ko"

# 打印构建摘要（含版本信息）
ver=$(strings "$KO" | grep -m1 -E '^vermagic=' || true)
if [ "$KSU_IMPL" = "bakasu" ]; then
	# BakaSU 的版本信息可从 Kconfig 读取，或从 git 描述中获取
	bakasu_version=$(git -C "$KSU_SRC_DIR" describe --tags 2>/dev/null || echo "unknown")
	echo "build_ksu_lkm: BakaSU ($bakasu_version), $(du -h "$KO" | cut -f1), $ver"
else
	echo "build_ksu_lkm: KernelSU $(git -C "$KSU_SRC_DIR" rev-parse --short HEAD), $(du -h "$KO" | cut -f1), $ver"
fi