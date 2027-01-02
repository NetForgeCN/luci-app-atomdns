# luci-app-atomdns

AtomDNS 的一体化 OpenWrt 包：主程序二进制、默认配置、内置 WebUI 与 LuCI 控制面板打包在同一个 ipk 里，装完即可用。

AtomDNS 是 [jasonxtt/atomdns](https://github.com/jasonxtt/atomdns)（Rust 重写的 MosDNS），单静态二进制，支持国内外 DNS 分流、FakeIP、路由学习、乐观缓存、DoH/DoT、SRS/geosite 规则与内置 WebUI。本包对应上游版本 **v0.9.0**。

## 功能

- 主程序：官方 musl 静态二进制，按目标架构自动选择（x86_64 / arm64 / armv7），编译期下载并做 SHA256 校验后随固件打包
- 内置 WebUI：随官方配置包提供，位于 `/usr/share/atomdns/ui/main/`
- LuCI 控制面板：启用开关、DNS / WebUI 端口、配置目录、打开 WebUI、重启服务
- procd 托管：开机自启、异常重启、配置变更自动重载
- 升级保留：UCI 配置走 conffiles，运行时数据目录走 `keep.d`，sysupgrade 保留配置时不丢规则与缓存

程序本体的能力（分流规则、FakeIP、路由学习、乐观缓存、DoH/DoT、订阅与规则更新等）在内置 WebUI 里配置；LuCI 只负责开关、端口与入口。

## 端口与默认行为

| 项目 | 默认值 | 说明 |
|---|---|---|
| DNS 监听 | **2053** | 避开 dnsmasq 的 53；需接管局域网 DNS 时先停用 dnsmasq DNS 再改 53 |
| WebUI | **9099** | 明文 HTTP |
| 启用状态 | **关闭** | 安装后默认不启用，不影响现有网络 |
| 配置/数据目录 | `/etc/atomdns` | 首次启动从 `/usr/share/atomdns` 初始化，升级不丢规则与缓存 |

## 目录结构

包本体位于仓库的 `luci-app-atomdns/` 子目录，这是 OpenWrt feed 扫描所要求的两级结构（feed 根 → 包目录 → Makefile）。

```
<repo>/
├── LICENSE
├── README.md
└── luci-app-atomdns/                                  # 包目录（feed 扫描的单位）
    ├── Makefile                                       # 下载校验 + 打包 + luci.mk
    ├── htdocs/.../view/atomdns/status.js              # LuCI 视图
    ├── po/zh_Hans/luci-app-atomdns.po                 # 简体中文翻译（luci.mk 编译为 .lmo）
    ├── po/templates/luci-app-atomdns.pot              # 待翻译模板，由 scripts/check-po.py --update-pot 生成
    └── root/
        ├── etc/config/atomdns                         # UCI 配置（conffile）
        ├── etc/init.d/atomdns                         # procd 启动脚本
        ├── etc/uci-defaults/99-atomdns                # UCI 默认值与 rpcd 权限兜底
        ├── lib/upgrade/keep.d/luci-app-atomdns        # sysupgrade 保留数据目录
        ├── usr/libexec/rpcd/atomdns                   # ubus 方法：status / restart
        ├── usr/share/luci/menu.d/luci-app-atomdns.json    # 服务 → AtomDNS 菜单
        └── usr/share/rpcd/acl.d/luci-app-atomdns.json     # 访问控制
```

## 构建前提

- 构建主机需装 `unzip`，用于解压官方 `config_rust.zip`；编译树中需已安装 `feeds/luci`（本包包含 `$(TOPDIR)/feeds/luci/luci.mk`）。
- 两个外部资产 `atomdns-linux-<arch>.tar.gz` 与 `config_rust.zip` 由 `Download/` 规则挂在 `$(STAMP_PREPARED)` 上，编译期自动下载并校验 SHA256，开机不联网拉取。打包前还会检查归档成员路径，拒绝 `..`、绝对路径与盘符路径，避免解压路径穿越。需要提前拉取可执行 `make package/feeds/atomdns/luci-app-atomdns/download`。
- 版本与 HASH 由 `.github/workflows/bump-atomdns.yml` 每日检查上游 release 后自动更新；URL 中的 `v$(PKG_VERSION)` 随版本自动变化，无需单独维护。任一资产缺失、下载失败、大小不符或哈希与上游清单冲突时中止，保留旧值并记录日志（fail closed）。
- 支持 **x86_64 / aarch64 / armv7** 目标；其他架构（mips、armv5 / armv6 等）在编译阶段报错终止，不会静默打入不兼容的二进制。

## 接入与编译

feed 短名用 `atomdns`（不含 `-`：`scripts/feeds` 用 `\w+` 解析 feeds.conf 的名称段）：

```sh
echo 'src-git atomdns https://github.com/NetForgeCN/luci-app-atomdns.git' >> feeds.conf.default

./scripts/feeds update atomdns                 # 拉取源码并生成索引
./scripts/feeds install luci-app-atomdns      # 把包链接进 package/feeds/
```

`feeds update` 只生成索引，`feeds install` 才会创建 `package/feeds/atomdns/luci-app-atomdns` 软链，menuconfig 扫描的是 `package/` 目录树。

在 `make menuconfig` 里选中 **LuCI → Applications → luci-app-atomdns**，然后编译：

```sh
make package/feeds/atomdns/luci-app-atomdns/compile V=s

# 或整体编译
make -j$(nproc)
```

产物在 `bin/packages/<arch>/` 的 luci 子目录下，用 `opkg install` 安装单个 ipk 即可。

## 发布包（x86_64）

不用 OpenWrt buildroot 也能打出一个可安装的独立包——`scripts/build-atomdns-package.sh` 从上游 release 下载官方 `amd64-musl` 静态二进制与配置包，按 Makefile 里的 SHA256 校验后组装。产物的版本、release、哈希、维护者与许可证全部从 `luci-app-atomdns/Makefile` 读取，和 buildroot 编译保持一致；时间戳固定，同样的输入得到逐字节相同的包。

```sh
sh scripts/build-atomdns-package.sh                 # 默认读 Makefile 的 PKG_VERSION，输出到 dist/
sh scripts/build-atomdns-package.sh v0.8.1 out/     # 指定版本与输出目录
sh scripts/release-check.sh "" dist/                # 发版前结构与校验和自检
```

每个版本产出四个文件（版本号随 Makefile）：

| 文件 | 说明 |
|---|---|
| `luci-app-atomdns_<ver>-r<rel>_x86_64.ipk` / `.apk` | 主包：官方二进制 + 配置包 + LuCI 控制面板（架构 `x86_64`） |
| `luci-i18n-atomdns-zh-cn_<ver>-r<rel>_all.ipk` / `.apk` | 简体中文语言包（noarch） |
| `sha256sums.txt` | 上述四个包的校验和 |

ci 只跑静态检查；发版由 `.github/workflows/release.yml` 负责：推送 `v*` tag，或在 Actions 手动触发并填入与 Makefile 一致的版本，即构建并发布 GitHub Release（含四个包与校验和）。普通 push 不会发版。发布前会强制校验版本号与 Makefile 一致、包结构与校验和正确，tag 已存在时拒绝重复发布（手动重跑除外，用于修正资产）。

下载后先核验再安装：

```sh
sha256sum -c sha256sums.txt
opkg install luci-app-atomdns_<ver>-r<rel>_x86_64.ipk
# apk 系统：apk add --allow-untrusted luci-app-atomdns_<ver>-r<rel>_x86_64.apk
```

## 使用

1. 进入 **LuCI → 服务 → AtomDNS**，勾选「启用」。
2. 确认 DNS 端口（默认 2053）与 WebUI 端口（默认 9099），保存应用。
3. 服务运行后点 **打开 WebUI** 进入内置管理界面。
4. 首次启动自动初始化 `/etc/atomdns`，含默认规则、缓存目录与 WebUI 资源。

内置 WebUI 只提供明文 HTTP，LuCI 的「打开 WebUI」按钮固定以 `http://` 拼地址，不随 LuCI 自身的 HTTPS 切换。

## 本地化

界面中文来自 `po/zh_Hans/luci-app-atomdns.po`，由 `luci.mk` 在编译期用 `po2lmo` 编译成
`/usr/lib/lua/luci/i18n/atomdns.zh-cn.lmo`。

`po/` 目录按 LuCI 惯例由 `luci.mk` 另外生成一个独立包 `luci-i18n-atomdns-zh-cn`
（`PKGARCH:=all`，依赖本包）。它是 `HIDDEN` 包，menuconfig 里**不会单独列出**，选不选由语言本身决定：

中文开关在 luci-base 的 Translations 菜单里
（`LuCI → Modules → luci-base → Translations → Simplified Chinese (zh_Hans)`），对应 `CONFIG_LUCI_LANG_zh_Hans`。
只要在那里选了中文，本包的中文包默认就是 `y`，随镜像一起装上，不需要再单独勾任何东西。
这是 `luci.mk` 的 `DEFAULT:=LUCI_LANG_$(lang)||(ALL&&m)` 给的，用 OpenWrt 自带的 `conf` 实测：

| `.config` 里 | `CONFIG_PACKAGE_luci-i18n-atomdns-zh-cn` |
|---|---|
| `CONFIG_LUCI_LANG_zh_Hans=y` | `y`（进镜像） |
| `CONFIG_LUCI_LANG_zh_Hans=m` | `y`（进镜像） |
| 未选中文，但 `CONFIG_ALL=y`（全选用户态包） | `y` |
| 都没选 | 不安装（界面保持英文） |
| 选了中文但本包没选 | 不安装（`luci-app-atomdns` 依赖不满足） |

**注意语言名与包名后缀不是同一个字符串**，这是最容易看错的地方：`zh_Hans` 是语言开关名
（`LUCI_LANG_zh_Hans`）和 `po/` 的目录名，而包名与 lmo 文件名用的是 `luci.mk` 里的 LC 别名
`LUCI_LC_ALIAS.zh_Hans=zh-cn`（同族的还有 `zh_Hant=zh-tw`、`pt_BR=pt-br`）。所以：

- 包名是 `luci-i18n-atomdns-zh-cn`，不是 `-zh_Hans`
- 装出来的文件是 `atomdns.zh-cn.lmo`，不是 `atomdns.zh_Hans.lmo`
- 已有的中文包也一样（`luci-i18n-statistics-zh-cn` → `statistics.zh-cn.lmo`）

编译前可以直接确认：

```sh
grep -E 'LUCI_LANG_zh_Hans|PACKAGE_luci-i18n-atomdns-zh-cn' .config
```

翻译文件有两类容易漏的错，在运行时都不报错，只是静默回退英文，所以交给 CI 检查：

```sh
python3 scripts/check-po.py                  # 视图里的 _() 与 po/pot 逐条对账
python3 scripts/check-po.py --update-pot     # 改了视图里的英文原文后，重新生成 .pot
```

它校验：`msgid` 与视图里的字面量完全一致（打错字符、少一条、多一条都算失败）、`msgstr` 非空、
无重复 `msgid`、头部 `Language` 与目录名一致、`.pot` 与源码同步，以及视图中出现非字面量的
`_()` 调用时直接报错（否则扫描会静默漏掉字符串）。

## 端口与 DNS 接管

- 默认旁挂在 **2053**，不影响系统 dnsmasq，此时它只是一个独立 DNS 服务器，需手动把客户端或上游指向它。
- 若要接管局域网 DNS（占用 53），先停用 dnsmasq 的 DNS 监听（保留 DHCP），再把 `dns_port` 改为 `53`：

  ```sh
  uci set dnsmasq.@dnsmasq[0].port='0'
  uci set dnsmasq.@dnsmasq[0].dns_forward_max=0
  uci commit dnsmasq
  uci set atomdns.main.dns_port='53'
  uci commit atomdns
  /etc/init.d/dnsmasq restart
  /etc/init.d/atomdns restart
  ```

- AtomDNS 的「指定客户端直连」分流要求直面客户端，必须占用 53；旁挂在 2053 时该功能不可用。
- WebUI 端口改动后需重启服务，再用 LuCI 按钮打开新端口。

## UCI 配置项

| 选项 | 默认值 | 说明 |
|---|---|---|
| `enabled` | `0` | 是否启用，procd 开机自启 |
| `dns_port` | `2053` | DNS 监听端口（UDP/TCP） |
| `webui_port` | `9099` | 管理 API / WebUI 端口 |
| `config_dir` | `/etc/atomdns` | 配置与数据目录 |
| `log_file` | `/tmp/atomdns.log` | 日志文件路径 |

## 升级保留

数据目录 `/etc/atomdns/`（含 `config_custom.yaml`、订阅规则 `srs/` `adguard/`、缓存与学习数据）在首次启动时生成，不在 opkg conffiles 追踪范围内，因此由两份清单互补覆盖：

| 清单 | 覆盖内容 | 机制 |
|---|---|---|
| conffiles `/etc/config/atomdns` | UCI 配置（启用开关、端口、目录路径） | opkg 追踪 checksum |
| keep.d `/etc/atomdns` | 数据目录（规则、订阅、缓存、学习数据） | sysupgrade `find` 递归展开 |

在路由器上执行 `sysupgrade -l | grep atomdns` 可确认两份清单都生效。若把 `config_dir` 改到 `/etc/atomdns` 以外的路径，需把新路径一并写进 `root/lib/upgrade/keep.d/luci-app-atomdns`。

## 二进制变体

x86_64 使用官方 `amd64-musl` 静态版（零依赖，适配 OpenWrt 的 musl 环境）。官方另有 `amd64-v3`（AVX2）变体，但它是 glibc 动态链接（解释器 `/lib64/ld-linux-x86-64.so.2`），与 OpenWrt 的 musl 不兼容，故不采用。musl 二进制通过内置 WebUI 在线更新时仍会选用 musl 变体；arm 平台上在线更新功能自动关闭，固件内的版本升级建议通过重新编译本包完成，以保证校验值一致。

## 注意事项

- **端口**：9099 是 WebUI 默认端口，一般不与 OpenWrt 组件冲突；被占用时可在 UCI 中修改。
- **日志**：默认写到 `/tmp/atomdns.log`（内存文件系统）避免占用 flash；需长期留存可改到 `/etc/atomdns/atomdns.log`。
- **首次初始化**：配置目录缺少 `config_custom.yaml` 时只补齐缺失文件，已存在的文件（含用户修改过的规则）绝不覆盖，避免升级丢数据。UCI 中的端口与路径在使用前会做范围/路径校验，写入 `config_custom.yaml` 采用同目录临时文件 + 原子替换，失败时保留原文件；替换后还会逐条核对端口与日志行是否全部变为期望值，若上游或用户改动了引号/空格导致替换失效，则记录日志并拒绝启动（fail-closed），不会静默沿用旧端口。
- **脚本执行位**：打包钩子会统一设置 init.d、uci-defaults 与 rpcd 插件的可执行位，`uci-defaults` 另有一道开机兜底，保证 rpcd 只加载带 owner 可执行位插件的要求得到满足。
- **权限分离**：只读会话只能查询 UCI 与 `atomdns status`；`atomdns restart` 需要写权限。rpcd 插件对所有 UCI/版本字符串做 JSON 转义，重启失败会返回 `result: error` 而不是误报成功。AtomDNS 主进程本身以 root 运行：它需要写 `/etc/atomdns` 下的缓存/订阅/WebUI 配置与日志，并可能接管 53 端口；OpenWrt 的 capabilities 降权依赖 `procd-ujail` 与 `/etc/capabilities/atomdns.json` 及数据目录属主配合，故未强制启用，以免造成服务或 WebUI 功能失效。
- **URL 安全**：内置 WebUI 按钮只接受 1-65535 的纯数字端口并校验目标主机与当前页面一致，避免外部构造的 UCI 值造成开放重定向；窗口以 `noopener,noreferrer` 打开。
- **自动升级**：`.github/workflows/bump-atomdns.yml` 每日（或手动触发）运行 `python3 scripts/bump.py --apply`，从 Makefile 的 `ATOMDNS_RELEASE_URL` 推导上游仓库，检查最新 release 的四个必需资产（amd64-musl / arm64 / armv7 二进制与 `config_rust.zip`），直接下载计算 SHA256 并与上游更新清单交叉校验，然后更新 `PKG_VERSION`、全部 HASH 与 README 版本说明并提交到 main。无新版本时输出 `no update`，不产生提交。
- **本地 dry-run**：`python3 scripts/bump.py` 默认不写文件，只打印检测结果；确认无误后再用 `python3 scripts/bump.py --apply` 实际更新。网络失败或校验不通过时脚本以非零码退出并说明原因，绝不留下半更新状态。
- **CI**：`.github/workflows/ci.yml` 在 push / PR 时运行 `sh scripts/check.sh`，校验 shell/Python/JS/JSON/YAML 语法，并用 `scripts/check-po.py` 把 `po/` 与视图里的 `_()` 逐条对账（`msgid` 打错、`msgstr` 为空、`.pot` 过期都会失败）；action 以 commit SHA 固定并仅申请 `contents: read`。

## 许可证

本打包仓库以 **GPL-3.0-only** 授权，全文见 [LICENSE](LICENSE)。

- 上游程序：[jasonxtt/atomdns](https://github.com/jasonxtt/atomdns)（GPL-3.0）
- 上游文档：https://jasonxtt.github.io/atomdns/
