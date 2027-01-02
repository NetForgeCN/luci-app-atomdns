#!/bin/sh
# Offline static checks for luci-app-atomdns (used by CI and developers).
# Requires only sh, node and python3; nothing is installed into the package.
set -eu

cd "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
P=luci-app-atomdns

fail=0

check_sh() {
	for f do
		if sh -n "$f"; then
			echo "ok   sh -n $f"
		else
			echo "FAIL sh -n $f" >&2
			fail=1
		fi
	done
}

check_js() {
	command -v node >/dev/null 2>&1 || { echo "FAIL node not found" >&2; fail=1; return 0; }
	for f do
		if node --check "$f"; then
			echo "ok   node --check $f"
		else
			echo "FAIL node --check $f" >&2
			fail=1
		fi
	done
}

check_json() {
	command -v python3 >/dev/null 2>&1 || { echo "FAIL python3 not found" >&2; fail=1; return 0; }
	for f do
		if python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$f"; then
			echo "ok   python3 json $f"
		else
			echo "FAIL python3 json $f" >&2
			fail=1
		fi
	done
}

check_yaml() {
	command -v python3 >/dev/null 2>&1 || return 0
	python3 -c 'import yaml' >/dev/null 2>&1 || { echo "skip YAML parse (PyYAML unavailable)"; return 0; }
	for f do
		if python3 -c 'import sys,yaml; yaml.safe_load(open(sys.argv[1], encoding="utf-8"))' "$f"; then
			echo "ok   python3 yaml $f"
		else
			echo "FAIL python3 yaml $f" >&2
			fail=1
		fi
	done
}

check_python() {
	command -v python3 >/dev/null 2>&1 || { echo "FAIL python3 not found" >&2; fail=1; return 0; }
	for f do
		# 把 pyc 重定向到缓存目录，保持工作树干净。
		if PYTHONPYCACHEPREFIX="${TMPDIR:-/tmp}/luci-atomdns-pycache" python3 -m py_compile "$f"; then
			echo "ok   python3 -m py_compile $f"
		else
			echo "FAIL python3 -m py_compile $f" >&2
			fail=1
		fi
	done
}

check_sh \
	scripts/check.sh \
	scripts/build-atomdns-package.sh \
	scripts/release-check.sh \
	"$P/root/etc/init.d/atomdns" \
	"$P/root/etc/uci-defaults/99-atomdns" \
	"$P/root/usr/libexec/rpcd/atomdns"

check_js \
	"$P/htdocs/luci-static/resources/view/atomdns/status.js" \
	scripts/po2lmo.mjs \
	scripts/strip-tar-eof.mjs \
	scripts/write-apk-data-tar.mjs \
	scripts/write-ar-archive.mjs

check_json \
	"$P/root/usr/share/luci/menu.d/luci-app-atomdns.json" \
	"$P/root/usr/share/rpcd/acl.d/luci-app-atomdns.json"

check_python scripts/bump.py

if ! sh scripts/test-initd-ports.sh; then
	fail=1
fi

# 翻译文件对上两类检查都是盲区：语法检查看不见 po/，而一份 msgid 打错、msgstr 空着
# 或过期未更新的 po，在 LuCI 里只是静默回退英文，只有进 OpenWrt 编译才会炸。
# check-po.py 把 po/ 与视图里真实传给 _() 的字符串逐条比对。
if command -v python3 >/dev/null 2>&1; then
	if ! python3 scripts/check-po.py; then
		fail=1
	fi
else
	echo "FAIL python3 not found (needed by scripts/check-po.py)" >&2
	fail=1
fi

check_yaml .github/workflows/ci.yml .github/workflows/bump-atomdns.yml .github/workflows/release.yml

[ "$fail" -eq 0 ] || { echo "static checks failed" >&2; exit 1; }
echo "all static checks passed"
