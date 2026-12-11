# ImmortalWrt 24.10 极速缓存版云编译（Cudy TR3000 v1 112M）

基于 **ImmortalWrt 24.10 稳定版（Linux 6.6 内核）** 为 **Cudy TR3000 v1（112M NMBM 分区）** 定制的 **带三级缓存加速** GitHub Actions 云编译仓库。

## 相比基础版的提速与增强
- **跳过 `llvm-bpf` 源码编译**：启用 `CONFIG_BPF_TOOLCHAIN_HOST=y`，复用 Ubuntu 宿主机 `clang/llvm`，首次编译直接省下 40～50 分钟（首次约 **40～50 分钟**）。
- **工具链缓存（Toolchain Cache）**：仅对 `tools/`、`toolchain/` 及相关配置做哈希；只要上游没升级 GCC/musl，二次更新内核、拉新插件或增删软件包时 **0 秒跳过 `tools` 和 `toolchain`**，整轮编译只需 **15～25 分钟**。
- **下载包缓存（`dl/`）+ 编译器缓存（`ccache`）**：避免重复拉取源码包（并修复清理规则，不误删 `go-mod-cache` 小文件）；`ccache` 上限 2G 自动压缩，稳定控制在 GitHub 10GB 免费缓存额度内。
- **一键清缓存 & 自动发 Release**：
  - 触发工作流时把 `cache_version` 从 `v1` 改成 `v2` 即可强制重建全新工具链缓存；
  - 默认自动发布到 **GitHub Releases**，固件永久保留，不用解压 Artifact zip。

## 内置特性
- **分区布局**：自动适配 `0x5c0000 0x7000000`（112M UBI + 64 块 NMBM 保留区，与 `Cudy TR3000 v1 112M` 完全一致）
- **预装插件**：
  - `luci-app-nikki`（Mihomo 透明代理 + TProxy/Socket/TUN 完整依赖，已升级 Go 26.x 工具链）
  - `luci-theme-vantage` + `luci-app-vantage` + 中文包（默认主题为 Vantage，登录后首页直接进入 Vantage 仪表盘）
  - `luci-app-uugamebooster`（网易 UU 加速器 `xiaodoudou` 增强版，原生兼容 Nikki 共存 + 设备筛选，已内置 `iptables-nft`/`kmod-ipt-nat`/`unshare` 与 WAN 热插拔防抢跑）
  - `luci-app-filemanager`（网页文件管理）、`luci-app-advanced`（Kwrt 同款高级设置文本编辑器）、`luci-app-ttyd`（网页终端）、`luci-app-upnp`、`zram-swap`、`kmod-nft-fullcone`
- **附带 SSH 一键装机脚本**：`scripts/tr3000-setup.sh`（适合在纯净 24.10/25.12 底包上 2 分钟补装全部插件与设置）
- **默认配置**：
  - 主机名 `VSnet`、LAN IP `192.168.31.1`、时区 `Asia/Shanghai`、简体中文
  - 默认内置 `/etc/modules.conf` 开启 `mt7915e wed_enable=Y`（WED 无线硬件卸载）及软硬件流量卸载

## 使用方式

### 方式一：作为独立新仓库推送
```bash
cd TR3000-FastBuild
git init
git add .
git commit -m "ImmortalWrt 24.10 Cudy TR3000 v1 112M fast build with cache"
git branch -M main
git remote add origin https://github.com/<你的用户名>/<新仓库名>.git
git push -u origin main
```

### 方式二：等原仓库跑完后覆盖更新
直接把 `TR3000-FastBuild` 里的文件（含 `.github/`）覆盖到你原来的仓库目录后 `git add . && git commit && git push` 即可。

## 日常更新固件流程
1. 打开 GitHub 仓库 → **Actions** → **Build ImmortalWrt 24.10 (Cudy TR3000 v1 112M Fast)** → **Run workflow**。
2. 保持默认参数即可自动拉取最新 `openwrt-24.10` 安全更新与最新 `nikki` / `vantage`：
   - **首次运行**：约 40～50 分钟（顺带生成工具链 + `dl` + `ccache` 缓存）；
   - **后续每次更新**：约 **15～25 分钟**。
3. 完成后直接在仓库右侧 **Releases** 下载 `*-cudy_tr3000-v1-squashfs-sysupgrade.bin` 刷入即可（同属 24.10 之间日常更新可保留配置；**从 Kwrt 25.12 首次跨版本切换过来时，切记不要保留配置**）。
