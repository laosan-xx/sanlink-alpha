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

`PKG_VERSION` **不用手改**：解析 Makefile 时会去 GitHub 取 `laosan-xx/sanlink-alpha` 的最新
release tag（去掉前导 `v`），结果缓存 1 小时；取不到时依次回落镜像、过期缓存、最后兜底版本。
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

## 设备上的运行方式

```text
/etc/config/sanlink   ← 配置本体（UCI）。面板的 get_link / modify_link 读写的也是这里的
                         sanlink.common.server_addr / server_port / display_name / protocol / tls_enable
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
uci set sanlink.common.display_name='客厅路由器'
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
`client_id` / `enroll_code` / `display_name` / `protocol` / `tls_enable` / `pool_count` /
`tcp_mux` / `heartbeat_interval` / `dial_server_timeout` / `proxy_url` / `dns_server` /
`nat_hole_stun_server` / `udp_packet_size` / `terminal_enabled` / `log_to` / `log_level` /
`log_max_days` / `store_path`。

注意 `pool_count` 别指望写 `0` 能"关掉连接池"：客户端会把 `poolCount=0` 补成 `1`，
所以 init 在未配置时压根不输出这一项。

几个容易踩的点，已在包里处理：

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
