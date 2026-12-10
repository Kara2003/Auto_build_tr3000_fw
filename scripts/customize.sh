#!/usr/bin/env bash
set -euo pipefail

OPENWRT_DIR="${1:-openwrt}"
cd "${OPENWRT_DIR}"

echo ">>> [1/4] 添加第三方软件源 (nikki / vantage / uugamebooster)"
grep -q "OpenWrt-nikki" feeds.conf.default || \
  echo "src-git nikki https://github.com/nikkinikki-org/OpenWrt-nikki.git;main" >> feeds.conf.default

rm -rf package/vantage package/luci-app-uugamebooster
git clone --depth=1 https://github.com/anothaDev/luci-theme-vantage.git package/vantage
git clone --depth=1 https://github.com/lmq8267/luci-app-uugamebooster.git package/luci-app-uugamebooster
# 修正 uugamebooster Makefile 依赖写法 (+libstdcpp6 -> +libstdcpp，兼容 OpenWrt 24.10 buildroot)
find package/luci-app-uugamebooster -name "Makefile" -exec sed -i 's/+libstdcpp6/+libstdcpp/g' {} +

echo ">>> [2/4] 调整 Vantage 仪表盘默认首页优先级 (order: 0)"
VANTAGE_MENU=$(find package/vantage -path "*/menu.d/luci-app-vantage.json" | head -n 1 || true)
if [ -n "${VANTAGE_MENU}" ]; then
  echo "Found vantage menu: ${VANTAGE_MENU}"
  # 仅修改 menu.d 中顶层 admin/* 菜单项的 order 为 0（避免误改子菜单和 rpcd/acl.d）
  python3 - "${VANTAGE_MENU}" <<'PY'
import json, sys
path = sys.argv[1]
with open(path, 'r', encoding='utf-8') as f:
    data = json.load(f)
for k, v in data.items():
    if isinstance(v, dict) and '/' in k and k.count('/') == 1 and k.startswith('admin/'):
        v['order'] = 0
with open(path, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write('\n')
print("Updated menu order to 0 in", path)
PY
else
  echo "WARN: 未在 package/vantage 下找到 menu.d/*.json，跳过首页优先级修改"
fi

echo ">>> [3/4] 适配 Cudy TR3000 v1 112M UBI 分区 (0x5c0000 0x7000000，保留 NMBM)"
DTS_FILE="target/linux/mediatek/dts/mt7981b-cudy-tr3000-v1.dts"
DTSI_FILE="target/linux/mediatek/dts/mt7981b-cudy-tr3000-v1.dtsi"
PATCHED_UBI=0

for f in "${DTS_FILE}" "${DTSI_FILE}"; do
  [ -f "${f}" ] || continue
  if grep -q "0x5c0000 0x4000000" "${f}"; then
    sed -i 's/0x5c0000 0x4000000/0x5c0000 0x7000000/g' "${f}"
    echo "已将 ${f} 的 UBI 分区扩容为 112M (0x7000000)"
    PATCHED_UBI=1
  elif grep -q "0x5c0000 0x7000000" "${f}"; then
    echo "${f} 已经是 112M (0x7000000)"
    PATCHED_UBI=1
  fi
done

if [ "${PATCHED_UBI}" -ne 1 ]; then
  echo "ERROR: 未在 TR3000 DTS/DTSI 中找到预期的 0x5c0000 0x4000000 UBI 分区定义，请检查源码！"
  [ -f "${DTS_FILE}" ] && cat "${DTS_FILE}"
  [ -f "${DTSI_FILE}" ] && cat "${DTSI_FILE}"
  exit 1
fi

# 修改设备显示名方便识别（不改 compatible，保证 sysupgrade 兼容）
[ -f "${DTS_FILE}" ] && sed -i 's/model = "Cudy TR3000 v1";/model = "Cudy TR3000 v1 112M";/g' "${DTS_FILE}"

echo ">>> 校验修改后的 DTS:"
[ -f "${DTS_FILE}" ] && cat "${DTS_FILE}"

echo ">>> [4/4] 同步调整 filogic.mk 中 cudy_tr3000-v1 的 IMAGE_SIZE 为 114688k (112M)"
FILOGIC_MK="target/linux/mediatek/image/filogic.mk"
python3 - "${FILOGIC_MK}" <<'PY'
import re, sys
path = sys.argv[1]
with open(path, 'r', encoding='utf-8') as f:
    content = f.read()

pattern = re.compile(r'(define Device/cudy_tr3000-v1\b.*?endef)', re.S)
m = pattern.search(content)
if not m:
    print("WARN: 未找到 Device/cudy_tr3000-v1 定义块")
    sys.exit(0)

block = m.group(1)
new_block = re.sub(r'IMAGE_SIZE\s*:=\s*65536k', 'IMAGE_SIZE := 114688k', block)
if new_block != block:
    content = content[:m.start()] + new_block + content[m.end():]
    with open(path, 'w', encoding='utf-8') as f:
        f.write(content)
    print("Updated IMAGE_SIZE to 114688k in", path)
else:
    print("IMAGE_SIZE already updated or not 65536k, block unchanged.")
PY
