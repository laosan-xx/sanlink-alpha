# sanlink-alpha

这里是 sanlink 的**发布产物仓库**：放 Release 包，以及这些包的 **OpenWrt 应用（ipk）打包定义**。

- 源码：`laosan-xx/sanlink`（私有）
- 产物：本仓库，与源码仓库靠同名 tag（`vYY.MM.DD`）对齐
- OpenWrt 包：根目录的 `Makefile` + `files/`（只**取** Release 里的预编译二进制，不编译 Go 源码）

设备首次安装、自更新、Docker 构建都从这里下载，请不要删除已有的 Release。

## 目录结构

| 路径 | 作用 |
| --- | --- |
| `Makefile` | OpenWrt 包定义：按目标架构下载 `sanlink_<版本>_linux_<arch>.tar.gz`，装 `/usr/bin/sanlink` + UCI 配置 + init |
| `files/sanlink.config` | 默认 UCI 配置（`/etc/config/sanlink`，段名 `common`）：只留 `enabled` 与必填的 `server_addr`，其余走客户端默认值 |
| `files/sanlink.init` | procd init：把 UCI 渲染成 `/var/etc/sanlink.toml`，用 `-c` 拉起客户端 |
| `files/sanlink.uci-defaults` | 首次安装：建状态目录 `/etc/sanlink`（0700）、段名检查 |
| `hack/inject-enroll.sh` | 构建期把接入码注入出厂 UCI 配置（只在打包时跑，不进包） |

## 打包进固件

```sh
# 方式一：克隆进 OpenWrt 源码树的 package/ 下（推荐，调试时改完直接重编）
git clone https://github.com/laosan-xx/sanlink-alpha.git package/sanlink-alpha

# 方式二：加到 feeds.conf.default（后续 git pull 即可更新）
# src-git sanlinkalpha https://github.com/laosan-xx/sanlink-alpha.git

# 选择包 / 编译
make menuconfig      # Network -> Web Servers/Proxies -> sanlink
make package/sanlink-alpha/compile V=s
```

### 在 CloseWRT-CI 里自动编译（固件仓库的做法）

本仓库只放**包定义**，不编 Go 源码，所以没有独立 CI；实际是在 `CloseWRT-CI` 编固件时
顺手把这个包编进去。那边一共三处，缺一处都会静默少包：

| 位置 | 改动 | 作用 |
| --- | --- | --- |
| `Scripts/Packages.sh` | `UPDATE_PACKAGE "sanlink" "laosan-xx/sanlink-alpha" "main"` | 把本仓库 clone 到 `wrt/package/sanlink-alpha`（与 `frp` 同一套机制） |
| `Config/GENERAL.txt` | `CONFIG_PACKAGE_sanlink=y` | 真正选中包；只 clone 不选，`defconfig` 会直接丢掉它 |
| `.github/workflows/WRT-CORE.yml` | `env: SANLINK_ENROLL_CODE: ${{secrets.SANLINK_ENROLL_CODE}}` | 把 secret 变成 make 变量，打包时注入出厂接入码 |

三点说明：

- `UPDATE_PACKAGE` 是按 `package/<仓库名>` 放的，本仓库根目录就是 Makefile，所以 clone 完
  立刻能被 buildroot 扫到；不需要写 `feeds.conf.default`。
- 环境变量与 make 变量同名就够了（GNU make 会把环境变量导入成 make 变量），CI 里不用给
  `make` 加参数。变量名必须和 Makefile 里读的 `SANLINK_ENROLL_CODE` 一字不差。
- 版本查询优先走**不占 GitHub API 限额**的源（`releases/latest` 重定向、`releases.atom`、
  `git ls-remote` 标签），GitHub API（带 `GITHUB_TOKEN` 限额从 60 次/小时升到 5000 次/小时）
  只作后备——Actions runner 的共享出口 IP 被 403 时也不会退到旧版本。
  日常构建什么都不用配，默认就会自动跟随最新 release。

编出来的 ipk 留在构建机的 `wrt/bin/packages/<架构>/packages/` 下，**不**塞进固件 release
（固件 release 只放固件本身）。需要单独给已有设备升级时从那里取，纯静态二进制、只绑架构
不绑内核，同架构可以直接 `opkg install`。

`PKG_VERSION` **不用手改**：解析 Makefile 时会按
`1 小时缓存 -> releases/latest 重定向 -> releases.atom -> git ls-remote 标签 -> GitHub API`
的顺序取 `vYY.MM.DD` 并校验格式；全部在线源失败时才回落过期缓存、最后兜底版本。
为避免再次把兜底老版本悄悄编进固件，来源是过期缓存或兜底版本时 `Build/Prepare` 会直接报错中止
（如确需继续用该版本，加 `SANLINK_ALLOW_FALLBACK=1`；解析阶段仍绝不 `$(error)`，不会让
defconfig 跳过整个包）。
`PKG_HASH` 显式写成 `skip`——release 每次重发都会换产物，写死哈希必然对不上（留空不行，
download.pl 会把缺省值 `x` 当成哈希去校验然后直接报错）。

支持的目标架构（与 `hack/Makefile.cross-compiles` 一一对应）：

| OpenWrt `ARCH` | release 产物 | 说明 |
| --- | --- | --- |
| `aarch64` | `linux_arm64` | |
| `x86_64` | `linux_amd64` | |
| `arm` | `linux_arm_hf` / `linux_arm` | 默认硬浮点；`CONFIG_SOFT_FLOAT=y` 时取软浮点包（GOARM=5） |
| `mips` / `mipsel` | `linux_mips` / `linux_mipsle` | 只有软浮点构建，硬浮点硬件上同样能跑 |

包里只装**客户端** `sanlink`（OpenWrt 命令集）：`sanlinks`（服务端）只在 amd64/arm64 有构建，
`sanlink-linux`（Linux 命令集）也不属于路由器。

## 构建期预置接入码（可选）

想让刷好固件的设备**首次上线就自动归入某个面板账号**，编译时把账号的接入码传进来：

```sh
# 带码：出厂 /etc/config/sanlink 里就有 option enroll_code 'xxxx'
make package/sanlink-alpha/compile SANLINK_ENROLL_CODE=a1b2c3d4e5f6

# 不带码（默认）：标记块被整段删掉，设备落面板的「待认领」队列
make package/sanlink-alpha/compile
```

用环境变量传也一样（CI 里从 secret 注入更合适）：

```sh
SANLINK_ENROLL_CODE=a1b2c3d4e5f6 make package/sanlink-alpha/compile
```

仓库里的 `files/sanlink.config` 只放占位符 `@SANLINK_ENROLL_CODE@`，真实码由
`hack/inject-enroll.sh` 在打包时替换 —— 所以码不会进 git。码里只允许字母数字，
混进引号/空格会直接中断构建（坏配置在设备上的表现是"起不来"，不是"报错"）。

四个必须知道的点：

- **换码后必须重装包**：OpenWrt 有 stamp 缓存，只改这个变量不会重新打包，
  `make package/sanlink-alpha/compile` 会原样复用旧 ipk。要
  `make package/sanlink-alpha/{clean,compile}`。
- **码会进固件**：`/etc/config/sanlink` 在 squashfs 里可读，固件分发出去 = 账号级秘密分发出去。
  只适合自用/私发固件，公开固件请用不带码的默认构建。
- **已装设备不受影响**：`conffiles` 保护已存在的 `/etc/config/sanlink`；而且归属确认后客户端
  自己就把这行删了。换码只对"全新增设备 / 不保留配置刷机"生效。
- **换码不会踢人**：已归属设备重连根本不看码；待认领设备带的新码有效才会被认领。


## 设备上的运行方式

```text
/etc/config/sanlink   ← 配置本体（UCI）。面板的 get_link / modify_link 读写的也是这里的
                         sanlink.common.server_addr / server_port / protocol / tls_enable
        │  /etc/init.d/sanlink 每次启动渲染
        ▼
/var/etc/sanlink.toml ← 客户端实际加载的文件（-c 指向它）。手改无效，重启即被覆盖
        │
        ▼
/usr/bin/sanlink -c /var/etc/sanlink.toml   ← procd 托管，respawn 不限次数
        │
        ▼
/etc/sanlink/{device.key,proxies.json}      ← 设备身份私钥 / 面板下发的规则（客户端自己维护）
```

改配置的标准动作：

```sh
uci set sanlink.common.server_addr='sanlink.example.com'
uci set sanlink.common.server_port='7000'
uci commit sanlink && /etc/init.d/sanlink restart
```

`uci commit sanlink` 本身就会触发 reload（`procd_add_reload_trigger`），面板下发的
`modify_link`（`uci set` + `commit` + 重启）走的也是这条路。

出厂配置只有两项，能跑的最小集合：

```sh
config sanlink 'common'
	option enabled '1'
	option server_addr ''     # 唯一必填项
```

其余全部不写，由客户端自己补齐：端口 `7000`、协议 `tcp`、TLS 关、`login_fail_exit=false`、
日志 `console/info/3 天`、面板终端开启、`udpPacketSize=1500`、连接池 `1`、心跳与多路复用
用 TCPMux 默认。要改哪项就加同名 option（名字即 init 里的 key）：`server_port` /
`client_id` / `enroll_code` / `protocol` / `tls_enable` / `pool_count` /
`tcp_mux` / `heartbeat_interval` / `dial_server_timeout` / `proxy_url` / `dns_server` /
`nat_hole_stun_server` / `udp_packet_size` / `terminal_enabled` / `log_to` / `log_level` /
`log_max_days` / `store_path`。

注意 `pool_count` 别指望写 `0` 能"关掉连接池"：客户端会把 `poolCount=0` 补成 `1`，
所以 init 在未配置时压根不输出这一项。

几个容易踩的点，已在包里处理：

- **设备昵称不在设备配置里**：设备端已移除 `display_name` / `displayName` 字段，昵称由服务端设备记录维护、在面板上改；UCI 里残留的 `option display_name` 会被 init 忽略，不会渲染进 TOML。
- **`server_addr` 留空不启动**：`login_fail_exit` 默认 false，客户端会一直重连；空地址只会
  变成一条永远失败的重试循环，所以 init 直接拒绝启动并在日志里说明原因。
- **设备身份**：`client_id` 留空时由服务端首次登录分配，客户端自己 `uci set` 写回 UCI
  （不是写 TOML——TOML 只是渲染产物）。重启、升级后身份不变。
- **`device.key` 放在 `/etc/sanlink`**：客户端只在 `-c` 指向 `/var/etc/` 时才认这个目录；
  它也是 sysupgrade 会保留下来的位置（私钥丢了等于换了一台设备）。
- **visitor 段名只能用字母/数字/下划线**：OpenWrt 的 `functions.sh` 在段名含 `-` `.` 时会
  静默跳过整个段。要用别的名字，写 `option name` 覆盖（名字只影响展示与日志）。
- **`disabled` 语义**：`option enabled '0'` 时 init 不拉起进程，便于 LuCI / 脚本停机。

## 注意事项

- 客户端的**自更新**会覆盖 `/usr/bin/sanlink`，与 opkg 记录的文件归属冲突（功能不受影响，
  但 `opkg upgrade` 会再改回来）。制定固件策略时二选一：要么由固件/opkg 管版本，要么用自更新。
- 本包**不含 LuCI 界面**，只有 UCI + init。需要图形配置时另建 `luci-app-sanlink`，读写同一份
  `sanlink.common.*` 即可。
- 日志默认 `log.to = console`，由 procd 送 syslog：`logread -e sanlink`。要落盘就改
  `option log_to '/etc/sanlink/sanlink.log'`（注意 flash 写入量）。
