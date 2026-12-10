#!/bin/sh
# 把接入码注入出厂 UCI 配置（OpenWrt 包构建期调用，不随包发布）。
#
# 用法：sh hack/inject-enroll.sh <接入码> <目标 /etc/config/sanlink>
#
# 两种结果：
#   接入码为空 -> 删掉 SANLINK-ENROLL-BEGIN/END 标记块，出厂配置里没有这一项
#                 （等价面板上"不带 --code 安装"，设备首次接入会落「待认领」）
#   接入码非空 -> 替换占位符并清掉标记行，设备烧好首次上线即归入该账号
#
# 只接受字母数字：这个值要原样落进 UCI 的单引号里，混进引号/空格/换行会把整份
# 配置写坏，而坏配置在设备上的表现是"起不来"，不是"报错"。

set -eu

code="${1:-}"
target="${2:-}"

if [ -z "$target" ]; then
	echo "用法: sh hack/inject-enroll.sh <接入码|''> <目标文件>" >&2
	exit 1
fi
[ -f "$target" ] || {
	echo "ERROR: $target 不存在" >&2
	exit 1
}

if [ -z "$code" ]; then
	sed -i '/SANLINK-ENROLL-BEGIN/,/SANLINK-ENROLL-END/d' "$target"
	exit 0
fi

# 用 grep 而不是 case 做校验：错误信息能直接说清是哪个字符不合法。
if printf '%s' "$code" | grep -qv '^[A-Za-z0-9]*$'; then
	echo "ERROR: SANLINK_ENROLL_CODE 只能包含字母和数字，收到: $code" >&2
	exit 1
fi

sed -i -e "s/@SANLINK_ENROLL_CODE@/$code/" \
	-e '/SANLINK-ENROLL-BEGIN/d' \
	-e '/SANLINK-ENROLL-END/d' \
	"$target"

# 只回显长度：构建日志经常被公开存档，码本身不该出现在里面。
echo "sanlink: 已注入接入码（长度 ${#code}）"
