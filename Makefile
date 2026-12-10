include $(TOPDIR)/rules.mk

PKG_NAME:=sanlink

# 可选的构建期注入项：
#   SANLINK_ENROLL_CODE=<12 位 hex>   出厂配置里预置接入码，设备首次上线即归入该账号
# 用法：make package/sanlink-alpha/compile SANLINK_ENROLL_CODE=a1b2c3d4e5f6
#       （也可以用环境变量传；CI 里从 secret 注入，仓库里始终只有占位符）
# 换码后必须整包重装，否则复用的还是上一次的 ipk：
#   make package/sanlink-alpha/clean && make package/sanlink-alpha/compile

# 兜底版本：仅当所有 API 都访问不到、且本地也没有缓存时启用，保证 PKG_VERSION 永不为空
SANLINK_FALLBACK_VERSION:=26.11.19

# 查询结果缓存到 $(TOPDIR)/tmp，1 小时内不再联网
SANLINK_LATEST_CACHE:=$(TOPDIR)/tmp/.sanlink-latest-$(PKG_NAME)

# 依次尝试的 API，取第一个可用的（GitHub 官方 + GH 镜像；CI 里官方 API 通常直连可用）
SANLINK_LATEST_APIS:= \
	https://api.github.com/repos/laosan-xx/sanlink-alpha/releases/latest \
	https://gh.2026178.xyz/api/repos/laosan-xx/sanlink-alpha/releases/latest \
	https://ghfast.top/https://api.github.com/repos/laosan-xx/sanlink-alpha/releases/latest

# 取版本号：有效缓存 -> 逐个 API -> 过期缓存 -> 兜底版本（任何情况下都保证有输出）
# tag 形如 v26.11.19，去掉前导 v 就是 PKG_VERSION（与 hack/package.sh 的产物命名一致）
SANLINK_LATEST=\
  cached=$$(cat "$(SANLINK_LATEST_CACHE)" 2>/dev/null); \
  if [ -s "$(SANLINK_LATEST_CACHE)" ]; then \
    mtime=$$(stat -c %Y "$(SANLINK_LATEST_CACHE)" 2>/dev/null || echo 0); \
    if [ $$(($$(date +%s) - mtime)) -lt 3600 ]; then echo "$$cached"; exit 0; fi; \
  fi; \
  for api in $(SANLINK_LATEST_APIS); do \
    v=$$(curl -fsSL --compressed --connect-timeout 8 --max-time 20 \
        -H "Accept: application/vnd.github+json" \
        $${GITHUB_TOKEN:+-H "Authorization: Bearer $$GITHUB_TOKEN"} \
        "$$api" 2>/dev/null \
      | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n1); \
    if [ -n "$$v" ]; then \
      mkdir -p "$(TOPDIR)/tmp"; echo "$$v" > "$(SANLINK_LATEST_CACHE)"; echo "$$v"; exit 0; \
    fi; \
  done; \
  if [ -n "$$cached" ]; then echo "$$cached"; exit 0; fi; \
  echo "sanlink: 获取最新版本号失败，使用兜底版本 $(SANLINK_FALLBACK_VERSION)" >&2; \
  echo "$(SANLINK_FALLBACK_VERSION)"

PKG_VERSION:=$(strip $(shell $(SANLINK_LATEST)))
PKG_RELEASE:=1

# 取不到版本号就退回兜底版本，绝不用 $(error) 打断解析。
# 原因：defconfig 阶段 OpenWrt 会 dump 每个包的 Makefile，一旦这里解析失败，
# 它只会打印一行 ERROR 然后跳过整个包（CI 不会失败），
# 最终表现就是"编译成功但固件里没有 sanlink"。
ifeq ($(PKG_VERSION),)
  PKG_VERSION:=$(SANLINK_FALLBACK_VERSION)
endif

# 预编译二进制来自公开产物仓库 laosan-xx/sanlink-alpha 的 release
# （源码在私有库 laosan-xx/sanlink，不参与 OpenWrt 编译）。
# 每个架构一个包：sanlink_<版本>_linux_<arch>.tar.gz，顶层目录同名。
PKG_SOURCE_URL:=https://github.com/laosan-xx/sanlink-alpha/releases/download/v$(PKG_VERSION)/

# release 每次更新哈希都会变，无法写死。注意：留空并不等于跳过校验——download.mk 会把缺省
# 值 "x" 传给 download.pl，而 download.pl 只认 32/64 位十六进制或字面量 skip，收到 "x" 会直接
# die "Cannot find appropriate hash command"，所以这里必须显式写 skip
PKG_HASH:=skip

# 按目标架构选择 release asset（PKG_VERSION 自动取最新 release，无需手改）
# 架构矩阵见源码仓库 hack/Makefile.cross-compiles：
#   arm     = GOARM=5（软浮点）
#   arm_hf  = GOARM=7（硬浮点）
#   mips / mipsle 只有软浮点构建（GOMIPS=softfloat），硬浮点硬件上同样能跑
ifeq ($(ARCH),x86_64)
  SANLINK_ARCH:=amd64
endif
ifeq ($(ARCH),aarch64)
  SANLINK_ARCH:=arm64
endif
ifeq ($(ARCH),mipsel)
  SANLINK_ARCH:=mipsle
endif
ifeq ($(ARCH),mips)
  SANLINK_ARCH:=mips
endif
ifeq ($(ARCH),arm)
  ifeq ($(CONFIG_SOFT_FLOAT),y)
    SANLINK_ARCH:=arm
  else
    SANLINK_ARCH:=arm_hf
  endif
endif

# 关键：首次 defconfig 扫描包时，.config 里还没有 CONFIG_ARCH（它正是 defconfig 自己写进去的），
# 此时 $(ARCH) 为空，上面所有 ifeq 都落空。若这时撞上下面的 $(error)，本包会被 OpenWrt 跳过，
# 而后续 defconfig 会复用已生成的 tmp/.packageinfo 不再重扫，sanlink 就彻底从固件里消失了。
# 所以这里补一个占位值，保证 Makefile 在扫描阶段一定能被完整解析（文件名保持完整即可）。
# 真正 download/构建时 $(ARCH) 一定有效，会重新算出正确的 SANLINK_ARCH。
ifeq ($(strip $(ARCH)),)
  SANLINK_ARCH:=arm64
endif

# 走到这里 SANLINK_ARCH 仍为空，才说明目标架构真的没有预编译包
ifeq ($(strip $(SANLINK_ARCH)),)
  $(error sanlink: ARCH=$(ARCH) (SUBTARGET=$(SUBTARGET)) 没有对应的预编译包)
endif

PKG_SOURCE:=$(PKG_NAME)_$(PKG_VERSION)_linux_$(SANLINK_ARCH).tar.gz
# tarball 顶层目录名就是 sanlink_$(PKG_VERSION)_linux_$(SANLINK_ARCH)，默认解压到 $(BUILD_DIR) 后
# 正好落在 PKG_BUILD_DIR；不设的话默认 PKG_BUILD_DIR 是 sanlink-$(PKG_VERSION)，会找不到二进制
PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)_$(PKG_VERSION)_linux_$(SANLINK_ARCH)

PKG_MAINTAINER:=laosan-xx
PKG_LICENSE:=Apache-2.0
PKG_LICENSE_FILES:=LICENSE

PKG_BUILD_PARALLEL:=1

include $(INCLUDE_DIR)/package.mk

# 不编译，直接使用发布的二进制；解压后确认目录结构符合预期
define Build/Prepare
	$(call Build/Prepare/Default)
	echo "sanlink: ARCH=$(ARCH) SANLINK_ARCH=$(SANLINK_ARCH) VERSION=$(PKG_VERSION)"
	[ -x "$(PKG_BUILD_DIR)/sanlink" ] || { \
		echo "ERROR: $(PKG_BUILD_DIR)/sanlink 不存在，release tarball 目录结构与预期不符"; \
		exit 1; \
	}
endef

# 不编译，直接使用发布的二进制
define Build/Compile
	true
endef

define Package/sanlink
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=sanlink - Sanlink device client
  URL:=https://github.com/laosan-xx/sanlink
  DEPENDS:=
endef

define Package/sanlink/description
  sanlink is the OpenWrt device client of Sanlink: it connects the router to a
  sanlinks server and exposes the router's built-in entries (LuCI, nikki panel)
  plus panel-pushed rules. Configuration lives in UCI (/etc/config/sanlink);
  the init script renders it into /var/etc/sanlink.toml on every start, and
  device state (device.key, panel-pushed proxies.json) lives in /etc/sanlink.
endef

define Package/sanlink/conffiles
/etc/config/sanlink
endef

define Package/sanlink/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/sanlink $(1)/usr/bin/sanlink

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/sanlink.config $(1)/etc/config/sanlink

	# 构建期注入接入码（可选）：make ... SANLINK_ENROLL_CODE=a1b2c3d4e5f6
	#   不注入 -> 删掉标记块，出厂配置里没有这一项（等价面板上"不带 --code 安装"）
	#   注入   -> 换成真实码并清掉标记，设备烧好首次上线即归入该账号
	# 逻辑放在 hack/inject-enroll.sh：recipe 里拼多行 shell 太容易被引号咬，
	# 而且这份脚本可以脱离 make 单独跑（换码调试时直接 `sh hack/inject-enroll.sh 码 文件`）。
	# 前面加 @ 是为了不把码回显进构建日志。
	# 脚本缺失/码非法都必须中断构建：静默跳过会产出带 @SANLINK_ENROLL_CODE@ 占位符的坏配置。
	@sh ./hack/inject-enroll.sh '$(SANLINK_ENROLL_CODE)' $(1)/etc/config/sanlink || { echo "ERROR: 接入码注入失败（hack/inject-enroll.sh 缺失，或接入码含非字母数字）" >&2; exit 1; }

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/sanlink.init $(1)/etc/init.d/sanlink

	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/sanlink.uci-defaults $(1)/etc/uci-defaults/90-sanlink

	# 设备状态目录：device.key / proxies.json 落在这里（客户端自己创建文件，
	# 目录由 uci-defaults 保证存在且 0700）
	$(INSTALL_DIR) $(1)/etc/sanlink
endef

$(eval $(call BuildPackage,sanlink))
