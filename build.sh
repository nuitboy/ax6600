#!/usr/bin/env bash

set -e

# 定位 wrt_core，兼容仓库根目录或上级目录调用。
if [ -d "wrt_core" ]; then
    WRT_CORE_PATH="wrt_core"
elif [ -d "../wrt_core" ]; then
    WRT_CORE_PATH="../wrt_core"
else
    echo "Error: wrt_core directory not found!"
    exit 1
fi

BASE_PATH=$(cd "$WRT_CORE_PATH" && pwd)

Dev=$1
Build_Mod=$2

SUPPORTED_DEVS=()

# 只有 compilecfg 与 deconfig 同名成对存在的设备才可构建。
collect_supported_devs() {
    local ini_file
    local dev_key
    local IFS

    SUPPORTED_DEVS=()

    for ini_file in "$BASE_PATH"/compilecfg/*.ini; do
        [[ -f "$ini_file" ]] || continue

        dev_key=$(basename "$ini_file" .ini)
        if [[ -f "$BASE_PATH/deconfig/$dev_key.config" ]]; then
            SUPPORTED_DEVS+=("$dev_key")
        fi
    done

    if [[ ${#SUPPORTED_DEVS[@]} -eq 0 ]]; then
        return
    fi

    IFS=$'\n' SUPPORTED_DEVS=($(printf '%s\n' "${SUPPORTED_DEVS[@]}" | LC_ALL=C sort))
}

print_usage() {
    echo "Usage: $0 <device> [debug]"
}

print_supported_devs() {
    local index

    echo "Supported devices:"
    for ((index = 0; index < ${#SUPPORTED_DEVS[@]}; index++)); do
        printf "  %d) %s\n" "$((index + 1))" "${SUPPORTED_DEVS[index]}"
    done
}

prompt_select_dev() {
    local input
    local selected_index

    while true; do
        print_supported_devs
        printf "Select device by number (q to quit): "

        if ! read -r input; then
            echo
            echo "Cancelled."
            exit 1
        fi

        if [[ "$input" =~ ^[[:space:]]*[qQ][[:space:]]*$ ]]; then
            echo "Cancelled."
            exit 1
        fi

        if [[ "$input" =~ ^[[:space:]]*([0-9]+)[[:space:]]*$ ]]; then
            selected_index=${BASH_REMATCH[1]}
            if ((selected_index >= 1 && selected_index <= ${#SUPPORTED_DEVS[@]})); then
                Dev=${SUPPORTED_DEVS[selected_index - 1]}
                return
            fi
        fi

        echo "Invalid selection. Please enter a number between 1 and ${#SUPPORTED_DEVS[@]}."
    done
}

prompt_select_build_mode() {
    local input

    while true; do
        echo "Build mode:"
        echo "  1) normal"
        echo "  2) debug"
        printf "Select build mode (1-2, q to quit): "

        if ! read -r input; then
            echo
            echo "Cancelled."
            exit 1
        fi

        if [[ "$input" =~ ^[[:space:]]*[qQ][[:space:]]*$ ]]; then
            echo "Cancelled."
            exit 1
        fi

        if [[ "$input" =~ ^[[:space:]]*1[[:space:]]*$ ]]; then
            Build_Mod=""
            return
        fi

        if [[ "$input" =~ ^[[:space:]]*2[[:space:]]*$ ]]; then
            Build_Mod="debug"
            return
        fi

        echo "Invalid selection. Please enter 1 or 2."
    done
}

is_interactive_terminal() {
    [[ -t 0 && -t 1 ]]
}

if [[ $# -eq 0 ]]; then
    collect_supported_devs

    if [[ ${#SUPPORTED_DEVS[@]} -eq 0 ]]; then
        echo "Error: no supported devices found."
        exit 1
    fi

    if ! is_interactive_terminal; then
        print_usage
        print_supported_devs
        exit 1
    fi

    prompt_select_dev

    if [[ -z $Build_Mod ]]; then
        prompt_select_build_mode
    fi
fi

CONFIG_FILE="$BASE_PATH/deconfig/$Dev.config"
INI_FILE="$BASE_PATH/compilecfg/$Dev.ini"

if [[ ! -f $CONFIG_FILE ]]; then
    echo "Config not found: $CONFIG_FILE"
    exit 1
fi

if [[ ! -f $INI_FILE ]]; then
    echo "INI file not found: $INI_FILE"
    exit 1
fi

read_ini_by_key() {
    local key=$1
    awk -F"=" -v key="$key" '$1 == key {print $2}' "$INI_FILE"
}

remove_uhttpd_dependency() {
    local config_path="$BASE_PATH/../$BUILD_DIR/.config"
    local luci_makefile_path="$BASE_PATH/../$BUILD_DIR/feeds/luci/collections/luci/Makefile"

    if grep -q "CONFIG_PACKAGE_luci-app-quickfile=y" "$config_path" || grep -q "CONFIG_PACKAGE_luci-nginx=y" "$config_path"; then
        if [ -f "$luci_makefile_path" ]; then
            sed -i '/luci-light/d' "$luci_makefile_path"
            echo "Removed uhttpd (luci-light) dependency as nginx is enabled."
        fi
    fi
}

apply_config() {
    \cp -f "$CONFIG_FILE" "$BASE_PATH/../$BUILD_DIR/.config"
    
    if grep -qE "(ipq60xx|ipq807x)" "$BASE_PATH/../$BUILD_DIR/.config" &&
        ! grep -q "CONFIG_GIT_MIRROR" "$BASE_PATH/../$BUILD_DIR/.config"; then
        cat "$BASE_PATH/deconfig/nss.config" >> "$BASE_PATH/../$BUILD_DIR/.config"
    fi

    cat "$BASE_PATH/deconfig/compile_base.config" >> "$BASE_PATH/../$BUILD_DIR/.config"

    cat "$BASE_PATH/deconfig/docker_deps.config" >> "$BASE_PATH/../$BUILD_DIR/.config"

    cat "$BASE_PATH/deconfig/proxy.config" >> "$BASE_PATH/../$BUILD_DIR/.config"

    cat "$BASE_PATH/deconfig/busybox.config" >> "$BASE_PATH/../$BUILD_DIR/.config"

    if [ "$Dev" = "jdcloud_ipq60xx_immwrt" ] && \
       grep -q "^CONFIG_TARGET_qualcommax_ipq60xx=y" "$BASE_PATH/../$BUILD_DIR/.config"; then
        # ImmortalWrt ipq60xx 基线默认拉入 ath11k/mac80211，且其 backports-7.2 与
        # ath11k 补丁不兼容；本固件按 lib 版规格去 WiFi 驱动，显式禁用相关内核包。
        cat >> "$BASE_PATH/../$BUILD_DIR/.config" <<'EOF'
CONFIG_PACKAGE_kmod-ath11k=n
CONFIG_PACKAGE_kmod-ath11k-ahb=n
CONFIG_PACKAGE_kmod-ath11k-pci=n
CONFIG_PACKAGE_kmod-mac80211=n
CONFIG_PACKAGE_kmod-cfg80211=n
CONFIG_PACKAGE_ath11k-firmware-ipq6018-ddwrt=n
CONFIG_PACKAGE_ath11k-firmware-qcn9074-ddwrt=n
EOF
    fi
}

# 读取设备元信息，确定上游源码和构建目录。
REPO_URL=$(read_ini_by_key "REPO_URL")
REPO_BRANCH=$(read_ini_by_key "REPO_BRANCH")
REPO_BRANCH=${REPO_BRANCH:-main}
BUILD_DIR=$(read_ini_by_key "BUILD_DIR")
COMMIT_HASH=$(read_ini_by_key "COMMIT_HASH")
COMMIT_HASH=${COMMIT_HASH:-none}

if [[ -d action_build ]]; then
    # GitHub Actions 使用 action_build 作为固定构建目录。
    BUILD_DIR="action_build"
fi

"$BASE_PATH/update.sh" "$REPO_URL" "$REPO_BRANCH" "$BUILD_DIR" "$COMMIT_HASH"

apply_config
remove_uhttpd_dependency

cd "$BASE_PATH/../$BUILD_DIR"
make defconfig

if [ "$Dev" = "jdcloud_ipq60xx_immwrt" ]; then
    # defconfig 可能依据 target DEFAULT_PACKAGES 重新启用 WiFi 驱动，这里再压一次。
    for sym in CONFIG_PACKAGE_kmod-ath11k CONFIG_PACKAGE_kmod-ath11k-ahb \
               CONFIG_PACKAGE_kmod-ath11k-pci CONFIG_PACKAGE_kmod-mac80211 \
               CONFIG_PACKAGE_kmod-cfg80211 CONFIG_PACKAGE_ath11k-firmware-ipq6018-ddwrt \
               CONFIG_PACKAGE_ath11k-firmware-qcn9074-ddwrt; do
        sed -i 's/^'"${sym}"'=[ym]/'"${sym}"'=n/' "$BASE_PATH/../$BUILD_DIR/.config"
    done
    if [ -f "$BASE_PATH/../$BUILD_DIR/target/linux/qualcommax/ipq60xx/target.mk" ]; then
        sed -i 's/ath11k-firmware-ipq6018-ddwrt//g' "$BASE_PATH/../$BUILD_DIR/target/linux/qualcommax/ipq60xx/target.mk"
    fi
    # ath.mk 无条件为 ath11k 打开 CPTCFG_ATH11K_NSS_MESH_SUPPORT，而 subsys/300
    # 只在 CPTCFG_MAC80211_MESH 下才向 struct ieee80211_ops 声明
    # .config_mesh_offload_path；nss.config 关掉 MAC80211_MESH 会造成宏不匹配、
    # mac.c 编译报 'const struct ieee80211_ops' has no member named
    # 'config_mesh_offload_path'。这里打开 mac80211 mesh 编译开关以对齐两套宏。
    sed -i '/^CONFIG_PACKAGE_MAC80211_MESH=/d' "$BASE_PATH/../$BUILD_DIR/.config"
    echo 'CONFIG_PACKAGE_MAC80211_MESH=y' >> "$BASE_PATH/../$BUILD_DIR/.config"
    # 同时在源码 DEFAULT_PACKAGES 层去掉 ath11k 内核模块，避免 defconfig/依赖解析重新拉入。
    if [ -f "$BASE_PATH/../$BUILD_DIR/target/linux/qualcommax/Makefile" ]; then
        sed -i 's/kmod-ath11k kmod-ath11k-ahb kmod-ath11k-pci //g' "$BASE_PATH/../$BUILD_DIR/target/linux/qualcommax/Makefile"
    fi
    echo '=== [imm-nowifi] wifi symbols in .config ==='
    grep -E '^(CONFIG_PACKAGE_kmod-(ath11k|mac80211|cfg80211)|CONFIG_PACKAGE_MAC80211_MESH|CONFIG_PACKAGE_ath11k-firmware)' "$BASE_PATH/../$BUILD_DIR/.config" || true
    # ImmortalWrt 003-compat-database-trackers-core-linux-6.18.patch 删掉了
    # ecm_conntrack_notifier.c 的 CONFIG_NF_CONNTRACK_CHAIN_EVENTS 分支，强行用旧的
    # nf_ct_event_notifier API；但该内核构建启用了 chain events，nf_conntrack_register_notifier
    # 需要 struct notifier_block *。补一个 016 补丁恢复 chain 分支。
    ecm_patch_dir="$BASE_PATH/../$BUILD_DIR/package/qca-nss/qca-nss-ecm/patches"
    if [ -d "$ecm_patch_dir" ]; then
        install -Dm644 "$BASE_PATH/patches/imm-nss-ecm-conntrack-chain-6.18.patch" \
            "$ecm_patch_dir/016-compat-conntrack-notifier-chain-linux-6.18.patch"
    fi
    # imm 基线默认启用 fullconenat-sonic（CONFLICTS 包含 kmod-ipt-fullconenat 等旧版包），
    # 而 docker_deps.config 打开了 kmod-ipt-fullconenat，opkg 安装阶段会报
    # "The following packages conflict with fullconenat-sonic" 导致固件打包失败。
    # 这里关闭旧版 fullconenat 内核模块与 iptables 扩展，保留 sonic 版。
    for sym in CONFIG_PACKAGE_kmod-ipt-fullconenat CONFIG_PACKAGE_kmod-nft-fullcone CONFIG_PACKAGE_iptables-mod-fullconenat CONFIG_PACKAGE_ip6tables-mod-fullconenat; do
        sed -i 's/^'"${sym}"'=[ym]/'"${sym}"'=n/' "$BASE_PATH/../$BUILD_DIR/.config"
    done
fi

if grep -qE "^CONFIG_TARGET_x86_64=y" "$CONFIG_FILE"; then
    DISTFEEDS_PATH="$BASE_PATH/../$BUILD_DIR/package/emortal/default-settings/files/99-distfeeds.conf"
    if [ -d "${DISTFEEDS_PATH%/*}" ] && [ -f "$DISTFEEDS_PATH" ]; then
        sed -i 's/aarch64_cortex-a53/x86_64/g' "$DISTFEEDS_PATH"
    fi
fi

if [[ $Build_Mod == "debug" ]]; then
    exit 0
fi

TARGET_DIR="$BASE_PATH/../$BUILD_DIR/bin/targets"
if [[ -d $TARGET_DIR ]]; then
    find "$TARGET_DIR" -type f \( -name "*.bin" -o -name "*.manifest" -o -name "*efi.img.gz" -o -name "*.itb" -o -name "*.fip" -o -name "*.ubi" -o -name "*rootfs.tar.gz" \) -exec rm -f {} +
fi

make download -j$(($(nproc) * 2))
make -j$(($(nproc) + 1)) || make -j1 V=s

FIRMWARE_DIR="$BASE_PATH/../firmware"
\rm -rf "$FIRMWARE_DIR"
mkdir -p "$FIRMWARE_DIR"
find "$TARGET_DIR" -type f \( -name "*.bin" -o -name "*.manifest" -o -name "*efi.img.gz" -o -name "*.itb" -o -name "*.fip" -o -name "*.ubi" -o -name "*rootfs.tar.gz" \) -exec cp -f {} "$FIRMWARE_DIR/" \;
\rm -f "$BASE_PATH/../firmware/Packages.manifest" 2>/dev/null

if [[ -d action_build ]]; then
    make clean
fi
