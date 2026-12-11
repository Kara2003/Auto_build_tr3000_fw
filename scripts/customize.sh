#!/usr/bin/env bash
set -euo pipefail

OPENWRT_DIR="${1:-openwrt}"
cd "${OPENWRT_DIR}"

echo ">>> [1/4] 添加第三方软件源 (nikki / vantage / uugamebooster / advanced)"
grep -q "OpenWrt-nikki" feeds.conf.default || \
  echo "src-git nikki https://github.com/nikkinikki-org/OpenWrt-nikki.git;main" >> feeds.conf.default

rm -rf package/vantage package/luci-app-uugamebooster package/luci-app-advanced
git clone --depth=1 https://github.com/anothaDev/luci-theme-vantage.git package/vantage
git clone --depth=1 https://github.com/xiaodoudou/luci-app-uugamebooster.git package/luci-app-uugamebooster
git clone --depth=1 https://github.com/sirpdboy/luci-app-advanced.git package/luci-app-advanced
# 移除 luci-app-advanced 自带的老版文件管理菜单入口，避免与官方新版 luci-app-filemanager 重复
find package/luci-app-advanced -name "fileassistant.lua" -delete
# 修正 uugamebooster Makefile 依赖写法 (+libstdcpp6 -> +libstdcpp，兼容 OpenWrt 24.10 buildroot)
find package/luci-app-uugamebooster -name "Makefile" -exec sed -i 's/+libstdcpp6/+libstdcpp/g' {} +
# 确保 init 脚本在打包前自带可执行权限
find package/luci-app-uugamebooster -path "*/init.d/*" -type f -exec chmod +x {} + 2>/dev/null || true
# 修正 uugamebooster postinst 在离线打包环境 ($IPKG_INSTROOT 非空) 下可能调用宿主命令报错的问题
python3 - <<'PY'
import glob, os, re

patched = 0
guard_make = 'if [ -n "$${IPKG_INSTROOT}" ]; then chmod +x "$${IPKG_INSTROOT}/etc/init.d/uugamebooster" "$${IPKG_INSTROOT}/etc/init.d/uuplugin" 2>/dev/null || true; exit 0; fi'

for mk in glob.glob('package/luci-app-uugamebooster/**/Makefile', recursive=True):
    with open(mk, 'r', encoding='utf-8', errors='ignore') as f:
        raw = f.read()
    content = raw.replace('\r\n', '\n')

    def repl(m):
        global patched
        block = m.group(0)
        print(f"=== Found postinst block in {mk} ===")
        print(block)
        if guard_make in block:
            return block
        lines = block.splitlines(True)
        insert_idx = 1
        if len(lines) > 1 and lines[1].lstrip().startswith('#!'):
            insert_idx = 2
        lines.insert(insert_idx, guard_make + '\n')
        patched += 1
        new_block = ''.join(lines)
        print(f"=== Patched postinst block in {mk} ===")
        print(new_block)
        return new_block

    new_content = re.sub(
        r'define\s+Package/[^\n]*/postinst[^\n]*\n.*?^[ \t]*endef',
        repl,
        content,
        flags=re.S | re.M,
    )
    if new_content != raw:
        with open(mk, 'w', encoding='utf-8', newline='\n') as f:
            f.write(new_content)

guard_sh = 'if [ -n "${IPKG_INSTROOT}" ]; then chmod +x "${IPKG_INSTROOT}/etc/init.d/uugamebooster" "${IPKG_INSTROOT}/etc/init.d/uuplugin" 2>/dev/null || true; exit 0; fi'
for root, _, files in os.walk('package/luci-app-uugamebooster'):
    for fn in files:
        if fn in ('postinst', 'postinst-pkg'):
            p = os.path.join(root, fn)
            with open(p, 'r', encoding='utf-8', errors='ignore') as f:
                c = f.read().replace('\r\n', '\n')
            if guard_sh not in c:
                lines = c.splitlines(True)
                idx = 1 if (lines and lines[0].lstrip().startswith('#!')) else 0
                lines.insert(idx, guard_sh + '\n')
                with open(p, 'w', encoding='utf-8', newline='\n') as f:
                    f.write(''.join(lines))
                patched += 1
                print(f"=== Patched standalone {p} ===")

print(f"Total uugamebooster postinst blocks patched: {patched}")
PY

echo ">>> [2/4] 调整 Vantage 仪表盘默认首页优先级 (order: 0)"
# 精准定位 luci-app-vantage 正式包内的 menu.d（实际文件名为 zz-luci-app-vantage.json，避免误匹配 prototypes/）
VANTAGE_MENU=$(find package/vantage/luci-app-vantage -path "*/menu.d/*.json" | head -n 1 || true)
if [ -n "${VANTAGE_MENU}" ]; then
  echo "Found vantage menu: ${VANTAGE_MENU}"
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
  echo "WARN: 未在 package/vantage/luci-app-vantage 下找到 menu.d/*.json，跳过首页优先级修改"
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

pattern = re.compile(r'(define Device/cudy_tr3000-v1(?:\s|$).*?endef)', re.S)
m = pattern.search(content)
if not m:
    print("ERROR: 未找到 Device/cudy_tr3000-v1 定义块")
    sys.exit(1)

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
