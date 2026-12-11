#!/bin/sh
# ==============================================================================
# Cudy TR3000 (ImmortalWrt 24.10 / OpenWrt 24.10 & 25.12) SSH 一键装机脚本
#
# 功能：在任意已刷好基础固件的路由器上，自动在线安装并配置：
#   1. 中文语言包 / 文件管理 / ttyd / UPnP / ZRAM / TProxy & FullCone 内核依赖
#   2. Nikki (Mihomo 透明代理) 官方软件源与插件
#   3. Vantage 主题 + 仪表盘，并自动设为默认主题与默认首页
#   4. 网易 UU 加速器 (xiaodoudou 增强版，支持主机/PC/手机 + 与 Nikki 共存)
#   5. 主机名 VSnet / 东八区 / 软硬流量卸载 / MT7915E WED 无线硬件卸载
#
# 用法（SSH 登录路由器后执行）：
#   sh tr3000-setup.sh
#
# 可选环境变量：
#   GH_PROXY="https://gh-proxy.com/"   # 国内直连 GitHub 慢时可加代理前缀
#   HOSTNAME_VAL="VSnet"               # 自定义主机名（默认 VSnet）
#   ENABLE_WED="1"                     # 是否开启 MT7915E WED（默认 1 开启，0 关闭）
#   SET_LAN_IP=""                      # 如需顺便改 LAN IP 可填 "192.168.31.1"（默认不改以免断 SSH）
# ==============================================================================

set -eu

GH_PROXY="${GH_PROXY:-}"
HOSTNAME_VAL="${HOSTNAME_VAL:-VSnet}"
ENABLE_WED="${ENABLE_WED:-1}"
SET_LAN_IP="${SET_LAN_IP:-}"
TMP_DIR="/tmp/tr3000-setup"

log()  { printf '\n\033[1;32m>>> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[WARN] %s\033[0m\n' "$*"; }
err()  { printf '\033[1;31m[ERROR] %s\033[0m\n' "$*" >&2; }

if [ "$(id -u)" -ne 0 ]; then
  err "请使用 root 身份执行此脚本。"
  exit 1
fi

# 统一处理 GH_PROXY 末尾斜杠
if [ -n "${GH_PROXY}" ]; then
  case "${GH_PROXY}" in
    */) ;;
    *) GH_PROXY="${GH_PROXY}/" ;;
  esac
  log "已启用 GitHub 加速前缀: ${GH_PROXY}"
fi

# 检测包管理器（24.10 为 opkg，25.12+ 为 apk）
if command -v apk >/dev/null 2>&1; then
  PKG_MGR="apk"
  PKG_EXT="apk"
elif command -v opkg >/dev/null 2>&1; then
  PKG_MGR="opkg"
  PKG_EXT="ipk"
else
  err "未找到 opkg 或 apk 包管理器，无法继续。"
  exit 1
fi
log "检测到包管理器: ${PKG_MGR} (包后缀 .${PKG_EXT})"

pkg_update() {
  if [ "${PKG_MGR}" = "apk" ]; then
    apk update
  else
    opkg update
  fi
}

pkg_install_try() {
  for p in "$@"; do
    if [ "${PKG_MGR}" = "apk" ]; then
      apk add "$p" || warn "安装失败或源中无此包（跳过）: $p"
    else
      opkg install "$p" || warn "安装失败或源中无此包（跳过）: $p"
    fi
  done
}

pkg_install_local() {
  if [ "${PKG_MGR}" = "apk" ]; then
    apk add --allow-untrusted "$@"
  else
    opkg install "$@"
  fi
}

fetch_file() {
  url="$1"
  out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 15 -o "${out}" "${url}"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 20 -O "${out}" "${url}"
  else
    uclient-fetch -q -T 20 -O "${out}" "${url}"
  fi
}

fetch_gh_release_assets() {
  repo="$1"
  pattern="$2"
  api_json="${TMP_DIR}/release_$(echo "${repo}" | tr '/' '_').json"

  # 优先直连 GitHub API，失败时回退到 GH_PROXY（如有）
  if ! fetch_file "https://api.github.com/repos/${repo}/releases/latest" "${api_json}"; then
    if [ -n "${GH_PROXY}" ]; then
      fetch_file "${GH_PROXY}https://api.github.com/repos/${repo}/releases/latest" "${api_json}"
    else
      err "无法访问 GitHub API (${repo})。如当前无代理，请加 GH_PROXY 前缀重试。"
      return 1
    fi
  fi

  ucode -l fs -e "
    let raw = fs.readfile('${api_json}');
    if (!raw) exit(1);
    let d = json(raw);
    let re = /${pattern}/;
    for (let a in (d.assets || [])) {
      if (a.name && match(a.name, re) && a.browser_download_url) {
        print(a.browser_download_url, '\n');
      }
    }
  "
}

rm -rf "${TMP_DIR}"
mkdir -p "${TMP_DIR}"

# ------------------------------------------------------------------------------
# 1. 更新官方源并安装基础组件与内核依赖
# ------------------------------------------------------------------------------
log "[1/5] 更新软件源并安装基础组件与内核依赖"
pkg_update
pkg_install_try \
  ca-bundle curl \
  luci-i18n-base-zh-cn luci-i18n-firewall-zh-cn \
  luci-app-filemanager luci-i18n-filemanager-zh-cn \
  luci-app-ttyd luci-i18n-ttyd-zh-cn \
  luci-app-upnp luci-i18n-upnp-zh-cn \
  kmod-nft-tproxy kmod-nft-socket kmod-inet-diag kmod-tun kmod-nft-fullcone kmod-ipt-nat \
  iptables-nft iptables-mod-extra unshare ip-full zram-swap ethtool nano libstdcpp6

# ------------------------------------------------------------------------------
# 2. 安装 Nikki (Mihomo) 官方源与插件
# ------------------------------------------------------------------------------
log "[2/5] 添加 Nikki 官方软件源并安装 nikki"
NIKKI_FEED_URL="${GH_PROXY}https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/feed.sh"
if fetch_file "${NIKKI_FEED_URL}" "${TMP_DIR}/nikki-feed.sh" && sh "${TMP_DIR}/nikki-feed.sh"; then
  pkg_update || warn "刷新 Nikki 软件源失败"
  pkg_install_try nikki luci-app-nikki luci-i18n-nikki-zh-cn
else
  warn "配置 Nikki 软件源失败，跳过并继续后续步骤（可稍后手动重试）。"
fi

# ------------------------------------------------------------------------------
# 3. 安装 Vantage 主题 + 仪表盘（含中文包，严格排除与硬件卸载冲突的 -traffic/-aps/-tailscale 插件），并设为默认首页
# ------------------------------------------------------------------------------
log "[3/5] 下载并安装 Vantage 主题与实时仪表盘"
VANTAGE_URLS=$(fetch_gh_release_assets "anothaDev/luci-theme-vantage" "^(luci-(theme|app)-vantage|luci-i18n-vantage(-theme)?-zh-cn)[-_][0-9].*\\.${PKG_EXT}\$" || true)
if [ -n "${VANTAGE_URLS}" ]; then
  VANTAGE_FILES=""
  VANTAGE_DL_OK=1
  for u in ${VANTAGE_URLS}; do
    fn="${TMP_DIR}/$(basename "${u}")"
    echo "Downloading ${u} ..."
    if fetch_file "${GH_PROXY}${u}" "${fn}"; then
      VANTAGE_FILES="${VANTAGE_FILES} ${fn}"
    else
      warn "下载失败: ${u}"
      VANTAGE_DL_OK=0
    fi
  done
  if [ "${VANTAGE_DL_OK}" = "1" ] && [ -n "${VANTAGE_FILES}" ]; then
    # shellcheck disable=SC2086
    pkg_install_local ${VANTAGE_FILES} || warn "Vantage 安装存在部分警告，请检查输出"
  fi

  VANTAGE_MENU=""
  for cand in /usr/share/luci/menu.d/zz-luci-app-vantage.json /usr/share/luci/menu.d/luci-app-vantage.json; do
    if [ -f "${cand}" ]; then
      VANTAGE_MENU="${cand}"
      break
    fi
  done
  if [ -n "${VANTAGE_MENU}" ]; then
    ucode -l fs -e "
      let f = '${VANTAGE_MENU}';
      let raw = fs.readfile(f);
      if (!raw) exit(1);
      let d = json(raw);
      for (let k in d) {
        if (type(d[k]) == 'object' && index(k, 'admin/') == 0 && length(split(k, '/')) == 2) {
          d[k].order = 0;
        }
      }
      fs.writefile(f, sprintf('%.2J\n', d));
    " && echo "已将 Vantage 仪表盘设为默认首页 (${VANTAGE_MENU}, order: 0)" || warn "修改 Vantage 菜单顺序失败"
  fi
else
  warn "未找到匹配 .${PKG_EXT} 的 Vantage Release 包，跳过安装。"
fi

# ------------------------------------------------------------------------------
# 4. 安装网易 UU 加速器 (xiaodoudou 增强版，支持与 Nikki 共存 + 设备筛选)
# ------------------------------------------------------------------------------
log "[4/5] 下载并安装网易 UU 加速器 (xiaodoudou/luci-app-uugamebooster)"
# 精确匹配 _all / -all 架构通用包，避免在 ARM64 (TR3000) 上误拉 x86_64 包
UU_URLS=$(fetch_gh_release_assets "xiaodoudou/luci-app-uugamebooster" "^luci-app-uugamebooster.*[_-]all\\.${PKG_EXT}\$" || true)
if [ -n "${UU_URLS}" ]; then
  for u in ${UU_URLS}; do
    fn="${TMP_DIR}/$(basename "${u}")"
    echo "Downloading ${u} ..."
    if fetch_file "${GH_PROXY}${u}" "${fn}"; then
      pkg_install_local "${fn}" || warn "UU 加速器安装存在报错，请检查输出"
    else
      warn "下载 UU 加速器失败: ${u}"
    fi
    break
  done
  chmod +x /etc/init.d/uugamebooster /etc/init.d/uuplugin 2>/dev/null || true
  # 写入 WAN 上线热插拔钩子：仅在 UCI 启用且未运行时加锁延迟补拉起
  mkdir -p /etc/hotplug.d/iface
  cat > /etc/hotplug.d/iface/99-uuplugin <<'EOF'
#!/bin/sh
[ "$ACTION" = "ifup" ] || exit 0
[ "$INTERFACE" = "wan" ] || exit 0
UU_INIT=""
for cand in /etc/init.d/uugamebooster /etc/init.d/uuplugin; do
  [ -x "${cand}" ] && UU_INIT="${cand}" && break
done
[ -n "${UU_INIT}" ] || exit 0
uu_is_enabled() {
  for cfg in uugamebooster uuplugin; do
    [ -f "/etc/config/${cfg}" ] && uci -q show "${cfg}" 2>/dev/null | grep -q "\.enabled='1'" && return 0
  done
  return 1
}
uu_is_enabled || exit 0
pidof uuplugin >/dev/null 2>&1 && exit 0
(
  LOCKDIR="/var/lock/uuplugin-hotplug.lock"
  mkdir -p /var/lock
  mkdir "${LOCKDIR}" 2>/dev/null || exit 0
  trap 'rmdir "${LOCKDIR}" 2>/dev/null || true' EXIT
  sleep 10
  uu_is_enabled || exit 0
  pidof uuplugin >/dev/null 2>&1 && exit 0
  "${UU_INIT}" restart
) >/dev/null 2>&1 &
EOF
  chmod +x /etc/hotplug.d/iface/99-uuplugin
else
  warn "未找到匹配 .${PKG_EXT} 的 luci-app-uugamebooster Release 包，跳过安装。"
fi

# ------------------------------------------------------------------------------
# 5. 应用系统配置、Vantage 主题、软硬卸载与 MT7915E WED
# ------------------------------------------------------------------------------
log "[5/5] 应用系统配置、软硬流量卸载与 WED 无线硬件卸载"
uci set system.@system[0].hostname="${HOSTNAME_VAL}"
uci set system.@system[0].timezone='CST-8'
uci set system.@system[0].zonename='Asia/Shanghai'
uci commit system

uci set luci.main.lang='zh_cn'
if [ -d /www/luci-static/vantage ]; then
  uci set luci.main.mediaurlbase='/luci-static/vantage'
fi
uci commit luci

uci set firewall.@defaults[0].flow_offloading='1'
uci set firewall.@defaults[0].flow_offloading_hw='1'
uci commit firewall

if [ "${ENABLE_WED}" = "1" ]; then
  if [ -f /etc/modules.conf ]; then
    grep -q "^options mt7915e wed_enable=Y" /etc/modules.conf 2>/dev/null || \
      echo "options mt7915e wed_enable=Y" >> /etc/modules.conf
  else
    echo "options mt7915e wed_enable=Y" > /etc/modules.conf
  fi
  grep -q "^/etc/modules.conf$" /etc/sysupgrade.conf 2>/dev/null || \
    echo "/etc/modules.conf" >> /etc/sysupgrade.conf
  echo "已写入 /etc/modules.conf (options mt7915e wed_enable=Y) 并加入升级保留列表"
fi

if [ -n "${SET_LAN_IP}" ]; then
  if [ -n "$(uci -q get network.lan.netmask)" ]; then
    uci set network.lan.ipaddr="${SET_LAN_IP%%/*}"
  else
    uci -q delete network.lan.ipaddr
    uci -q delete network.lan.netmask
    case "${SET_LAN_IP}" in
      */*) uci add_list network.lan.ipaddr="${SET_LAN_IP}" ;;
      *)   uci add_list network.lan.ipaddr="${SET_LAN_IP}/24" ;;
    esac
  fi
  uci commit network
  warn "已将 LAN IP 设为 ${SET_LAN_IP}，重启路由器后生效。"
fi

rm -rf "${TMP_DIR}" /tmp/luci-indexcache*
/etc/init.d/rpcd restart 2>/dev/null || true
/etc/init.d/uhttpd restart 2>/dev/null || true
/etc/init.d/firewall reload 2>/dev/null || true

log "全部安装与配置完成！"
echo "提示："
echo "  1. 请重启一次路由器（reboot），使 WED 无线硬件卸载和内核模块完全生效。"
echo "  2. 如需修改 LAN IP 为 192.168.31.1，可在网页端修改，或重跑时传入 SET_LAN_IP=192.168.31.1。"
echo "  3. 下次系统内常规升级后，直接再跑一遍本脚本即可秒恢复所有插件与设置。"
