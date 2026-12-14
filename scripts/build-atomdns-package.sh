#!/bin/sh
#
# Non-buildroot packaging for luci-app-atomdns (x86_64) and its translation.
#
# Usage:
#   scripts/build-atomdns-package.sh [VERSION [OUT_DIR]]
#
# Only x86_64 is packaged, using the official amd64-musl static binary and its
# SHA256 pin from the root Makefile. atomdns ships an architecture-specific
# binary (LUCI_PKGARCH is intentionally empty in the Makefile); this script
# deliberately targets x86_64 only, matching the buddycompile firmware target.
# The Chinese translation is noarch and is produced once per build.
# PKG_VERSION, PKG_RELEASE, hashes, maintainer and license are all read from
# the root Makefile so the local package agrees with the OpenWrt buildroot
# build and with scripts/bump.py's pins.
#
# The official binary and config bundle are downloaded from the pinned
# upstream release and verified against the Makefile SHA256 before anything is
# assembled. SOURCE_DATE_EPOCH (or a fixed default) is used for all timestamps
# so identical inputs produce identical package bytes.
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PKG_DIR="$ROOT_DIR/luci-app-atomdns"
cd "$ROOT_DIR"

make_value() {
	sed -n "s/^$1:=//p" "$PKG_DIR/Makefile" | head -n 1
}

MAKE_PKG_VERSION="$(make_value PKG_VERSION)"
PKG_RELEASE="$(make_value PKG_RELEASE)"
PKG_MAINTAINER="$(make_value PKG_MAINTAINER)"
PKG_LICENSE="$(make_value PKG_LICENSE)"
CONF_HASH="$(make_value ATOMDNS_CONF_HASH)"
for required in MAKE_PKG_VERSION PKG_RELEASE PKG_MAINTAINER PKG_LICENSE CONF_HASH; do
	if [ -z "$(eval "printf '%s' \"\$$required\"")" ]; then
		printf 'cannot read %s from Makefile\n' "$required" >&2
		exit 1
	fi
done

ARCH=x86_64
VERSION="${1:-$MAKE_PKG_VERSION}"
OUT_DIR="${2:-dist}"
PKG_VERSION="$(printf '%s' "$VERSION" | sed 's/^v//')"

# x86_64 uses the official amd64-musl static binary. The pinned SHA256 is the
# first ATOMDNS_BIN_HASH line in the Makefile (bump.py keeps it in sync), so
# there is no hash hardcoded in this script.
BIN_VARIANT=amd64-musl
BIN_HASH="$(sed -n 's/^  ATOMDNS_BIN_HASH:=//p' "$PKG_DIR/Makefile" | sed -n '1p')"
IPK_ARCH=x86_64
APK_ARCH=x86_64
if [ -z "$BIN_HASH" ]; then
	printf 'cannot read ATOMDNS_BIN_HASH for x86_64 from Makefile\n' >&2
	exit 1
fi

PKG_NAME=luci-app-atomdns
I18N_PKG_NAME=luci-i18n-atomdns-zh-cn
PKG_FILE_BASE="${PKG_NAME}_${PKG_VERSION}-r${PKG_RELEASE}_${IPK_ARCH}"
I18N_FILE_BASE="${I18N_PKG_NAME}_${PKG_VERSION}-r${PKG_RELEASE}_all"
RELEASE_URL="https://github.com/jasonxtt/atomdns/releases/download/v${PKG_VERSION}"
BIN_FILE="atomdns-linux-${BIN_VARIANT}.tar.gz"
CONF_FILE=config_rust.zip

need_cmd() {
	command -v "$1" >/dev/null 2>&1 || {
		printf 'required command not found: %s\n' "$1" >&2
		exit 1
	}
}
need_cmd tar
need_cmd gzip
need_cmd unzip
need_cmd curl
need_cmd node
if command -v sha256sum >/dev/null 2>&1; then
	sha256_of() { sha256sum "$1" | awk '{ print $1 }'; }
	sha256_list() { sha256sum "$@"; }
else
	need_cmd shasum
	sha256_of() { shasum -a 256 "$1" | awk '{ print $1 }'; }
	sha256_list() { shasum -a 256 "$@"; }
fi

export COPYFILE_DISABLE=1
export LC_ALL=C

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/luci-app-atomdns-build.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT HUP INT TERM

verify_checksum() {
	path=$1 expected=$2 label=$3
	if ! printf '%s' "$expected" | grep -Eq '^[0-9a-fA-F]{64}$'; then
		printf 'ERROR: invalid %s SHA256 in Makefile: %s\n' "$label" "$expected" >&2
		return 1
	fi
	actual=$(sha256_of "$path")
	if [ "$actual" != "$expected" ]; then
		printf 'ERROR: %s SHA256 mismatch: expected %s, got %s\n' "$label" "$expected" "$actual" >&2
		return 1
	fi
	printf 'ok   %s SHA256 %s\n' "$label" "$actual"
}

# Reject unsafe archive members before extraction (these are unpacked as root
# on the device). Covers absolute paths, parent traversal, drive letters,
# symlinks/devices and other special entries.
validate_tar() {
	archive=$1 label=$2
	listing="$TMP_DIR/${label}.listing"
	verbose="$TMP_DIR/${label}.verbose"
	tar -tzf "$archive" > "$listing" || {
		printf 'ERROR: %s is not a readable gzip tar\n' "$label" >&2; return 1; }
	tar -tvzf "$archive" > "$verbose" || {
		printf 'ERROR: cannot list %s members\n' "$label" >&2; return 1; }
	if awk '{ p=$0; sub(/^\.\//,"",p); if (p ~ /^\// || p ~ /(^|\/)\.\.(\/|$)/ || p ~ /\\/ || p ~ / -> /) bad=1 } END { exit bad ? 0 : 1 }' "$listing"; then
		printf 'ERROR: %s contains absolute/traversal/link paths\n' "$label" >&2; return 1
	fi
	if awk '/^[-d]/ { next } NF { bad=1 } END { exit bad ? 0 : 1 }' "$verbose"; then
		printf 'ERROR: %s contains links/devices/special files\n' "$label" >&2; return 1
	fi
}

validate_zip() {
	archive=$1
	listing="$TMP_DIR/conf.listing"
	unzip -Z1 "$archive" > "$listing" || {
		printf 'ERROR: config bundle is not a readable zip\n' "$label" >&2; return 1; }
	if grep -Eq '(^|/)\.\.(/|$)|^/|[A-Za-z]:[\\/]' "$listing"; then
		printf 'ERROR: config bundle contains unsafe paths\n' >&2; return 1
	fi
}

# Reproducibility.
BUILD_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"
case "$BUILD_EPOCH" in
	''|*[!0-9]*) printf 'ERROR: invalid SOURCE_DATE_EPOCH: %s\n' "$BUILD_EPOCH" >&2; exit 1 ;;
esac
export SOURCE_DATE_EPOCH="$BUILD_EPOCH"
TOUCH_STAMP="$(date -u -r "$BUILD_EPOCH" +%Y%m%d%H%M.%S 2>/dev/null || true)"
[ -n "$TOUCH_STAMP" ] || TOUCH_STAMP="$(date -u -d "@$BUILD_EPOCH" +%Y%m%d%H%M.%S 2>/dev/null || true)"
[ -n "$TOUCH_STAMP" ] || { printf 'ERROR: cannot format epoch %s\n' "$BUILD_EPOCH" >&2; exit 1; }
if tar --version 2>/dev/null | grep -q 'GNU tar'; then GNU_TAR=1; else GNU_TAR=0; fi

normalize_tree() { find "$1" -exec touch -t "$TOUCH_STAMP" {} + 2>/dev/null || true; }
write_file_list() {
	( cd "$1" && find . ! -name . | sed 's#^\./##' | LC_ALL=C sort ) > "$2"
}
tar_create_gz_from_dir() {
	tgz_out=$1 tgz_dir=$2 tgz_list="$TMP_DIR/$(basename "$1").list"
	normalize_tree "$tgz_dir"; write_file_list "$tgz_dir" "$tgz_list"
	if [ "$GNU_TAR" -eq 1 ]; then
		tar --format=ustar --owner=0 --group=0 --numeric-owner --no-recursion \
			--mtime="@$BUILD_EPOCH" -cf - -C "$tgz_dir" -T "$tgz_list" | gzip -9n > "$tgz_out"
	else
		tar --format=ustar --uid 0 --gid 0 --uname root --gname root --no-recursion \
			-cf - -C "$tgz_dir" -T "$tgz_list" | gzip -9n > "$tgz_out"
	fi
	rm -f "$tgz_list"
}
tar_create_segment_gz_from_list() {
	seg_out=$1 seg_dir=$2 seg_list=$3 seg_raw="${1%.gz}" seg_cut="$TMP_DIR/$(basename "$1").cut"
	normalize_tree "$seg_dir"
	if [ "$GNU_TAR" -eq 1 ]; then
		tar --format=ustar --owner=0 --group=0 --numeric-owner --no-recursion \
			--mtime="@$BUILD_EPOCH" -cf "$seg_raw" -C "$seg_dir" -T "$seg_list"
	else
		tar --format=ustar --uid 0 --gid 0 --uname root --gname root --no-recursion \
			-cf "$seg_raw" -C "$seg_dir" -T "$seg_list"
	fi
	node scripts/strip-tar-eof.mjs "$seg_raw" "$seg_cut"
	gzip -9n < "$seg_cut" > "$seg_out"
}
installed_size() { find "$1" -type f -exec wc -c {} + | awk 'END { print $1 + 0 }'; }
create_ipk() {
	ipk_out=$1 ipk_control=$2 ipk_data=$3 ipk_dir="$TMP_DIR/ipk-$(basename "$1" .ipk)"
	rm -rf "$ipk_dir"; mkdir -p "$ipk_dir"
	printf '2.0\n' > "$ipk_dir/debian-binary"
	cp "$ipk_data" "$ipk_dir/data.tar.gz"; cp "$ipk_control" "$ipk_dir/control.tar.gz"
	normalize_tree "$ipk_dir"
	node scripts/write-ar-archive.mjs "$ipk_out" \
		"debian-binary=$ipk_dir/debian-binary" \
		"control.tar.gz=$ipk_control" \
		"data.tar.gz=$ipk_data"
}
create_apk() {
	apk_out=$1 apk_control_dir=$2 apk_data_dir=$3 apk_name="$(basename "$1" .apk)"
	apk_clist="$TMP_DIR/$apk_name.control.list" apk_daraw="$TMP_DIR/$apk_name.data.tar"
	apk_dtar="$TMP_DIR/$apk_name.data.tar.gz" apk_ctar="$TMP_DIR/$apk_name.control.tar.gz"
	node scripts/write-apk-data-tar.mjs "$apk_data_dir" "$apk_daraw"
	gzip -9n < "$apk_daraw" > "$apk_dtar"
	printf 'datahash = %s\n' "$(sha256_of "$apk_dtar")" >> "$apk_control_dir/.PKGINFO"
	{ printf '.PKGINFO\n'; ( cd "$apk_control_dir" && find . ! -name . ! -name .PKGINFO | sed 's#^\./##' | LC_ALL=C sort ); } > "$apk_clist"
	tar_create_segment_gz_from_list "$apk_ctar" "$apk_control_dir" "$apk_clist"
	cat "$apk_ctar" "$apk_dtar" > "$apk_out"
}

# postinst/postrm: clear LuCI caches and restart rpcd after install/upgrade.
write_postinst() {
	cat > "$1" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT:-}" ] && exit 0
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
if [ -x /etc/init.d/rpcd ]; then
	/etc/init.d/rpcd restart >/dev/null 2>&1 || true
fi
exit 0
EOF
	chmod 755 "$1"
}
write_postrm() {
	cat > "$1" <<'EOF'
#!/bin/sh
[ -n "${IPKG_INSTROOT:-}" ] && exit 0
rm -f /tmp/luci-indexcache* 2>/dev/null || true
rm -rf /tmp/luci-modulecache/* 2>/dev/null || true
if [ -x /etc/init.d/rpcd ]; then
	/etc/init.d/rpcd restart >/dev/null 2>&1 || true
fi
exit 0
EOF
	chmod 755 "$1"
}

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

printf '== fetching official assets for %s (variant %s)\n' "$ARCH" "$BIN_VARIANT"
curl -fsSL --retry 3 --connect-timeout 20 "$RELEASE_URL/$BIN_FILE" -o "$TMP_DIR/$BIN_FILE"
curl -fsSL --retry 3 --connect-timeout 20 "$RELEASE_URL/$CONF_FILE" -o "$TMP_DIR/$CONF_FILE"
verify_checksum "$TMP_DIR/$BIN_FILE" "$BIN_HASH" "binary $BIN_FILE"
verify_checksum "$TMP_DIR/$CONF_FILE" "$CONF_HASH" "config $CONF_FILE"
validate_tar "$TMP_DIR/$BIN_FILE" bin
validate_zip "$TMP_DIR/$CONF_FILE"

# --- main package data tree ---
CONTROL_DIR="$TMP_DIR/control" DATA_DIR="$TMP_DIR/data" APK_CONTROL_DIR="$TMP_DIR/apk-control"
mkdir -p "$CONTROL_DIR" "$DATA_DIR" "$APK_CONTROL_DIR"
if [ -d "$PKG_DIR/htdocs" ]; then cp -R "$PKG_DIR/htdocs/." "$DATA_DIR/www/"; fi
if [ -d "$PKG_DIR/root" ]; then cp -R "$PKG_DIR/root/." "$DATA_DIR/"; fi

# Unpack the official binary into usr/bin and the config bundle into
# usr/share/atomdns, exactly as the Makefile's Build/Prepare hook does.
mkdir -p "$DATA_DIR/usr/bin" "$DATA_DIR/usr/share/atomdns"
tar -xzf "$TMP_DIR/$BIN_FILE" -C "$DATA_DIR/usr/bin"
( cd "$DATA_DIR/usr/share/atomdns" && unzip -oq "$TMP_DIR/$CONF_FILE" )
[ -f "$DATA_DIR/usr/bin/atomdns" ] || { printf 'ERROR: binary archive has no atomdns\n' >&2; exit 1; }
chmod 755 "$DATA_DIR/usr/bin/atomdns"
for f in etc/init.d/atomdns etc/uci-defaults/99-atomdns usr/libexec/rpcd/atomdns; do
	[ -f "$DATA_DIR/$f" ] && chmod 755 "$DATA_DIR/$f"
done

cat > "$CONTROL_DIR/control" <<EOF
Package: $PKG_NAME
Version: $PKG_VERSION-r$PKG_RELEASE
Architecture: $IPK_ARCH
Maintainer: $PKG_MAINTAINER
Depends: luci-base, rpcd, ca-certificates
Source: https://github.com/NetForgeCN/luci-app-atomdns
Section: luci
Priority: optional
Description: AtomDNS - Rust DNS splitter with WebUI and LuCI control
License: $PKG_LICENSE
EOF
write_postinst "$CONTROL_DIR/postinst"
write_postrm "$CONTROL_DIR/postrm"

tar_create_gz_from_dir "$TMP_DIR/control.tar.gz" "$CONTROL_DIR"
tar_create_gz_from_dir "$TMP_DIR/data.tar.gz" "$DATA_DIR"
create_ipk "$OUT_DIR/${PKG_FILE_BASE}.ipk" "$TMP_DIR/control.tar.gz" "$TMP_DIR/data.tar.gz"

cat > "$APK_CONTROL_DIR/.PKGINFO" <<EOF
pkgname = $PKG_NAME
pkgver = $PKG_VERSION-r$PKG_RELEASE
pkgdesc = AtomDNS - Rust DNS splitter with WebUI and LuCI control
url = https://github.com/NetForgeCN/luci-app-atomdns
builddate = $BUILD_EPOCH
packager = $PKG_MAINTAINER
size = $(installed_size "$DATA_DIR")
arch = $APK_ARCH
origin = $PKG_NAME
license = $PKG_LICENSE
depend = luci-base
depend = rpcd
depend = ca-certificates
EOF
write_postinst "$APK_CONTROL_DIR/.post-install"
cp "$APK_CONTROL_DIR/.post-install" "$APK_CONTROL_DIR/.post-upgrade"
cp "$CONTROL_DIR/postrm" "$APK_CONTROL_DIR/.post-deinstall"
create_apk "$OUT_DIR/${PKG_FILE_BASE}.apk" "$APK_CONTROL_DIR" "$DATA_DIR"
printf 'Wrote %s\n' "$OUT_DIR/${PKG_FILE_BASE}.ipk"
printf 'Wrote %s\n' "$OUT_DIR/${PKG_FILE_BASE}.apk"

# --- Chinese translation (noarch) ---
I18N_CONTROL_DIR="$TMP_DIR/i18n-control" I18N_DATA_DIR="$TMP_DIR/i18n-data" I18N_APK_CONTROL_DIR="$TMP_DIR/i18n-apk-control"
if [ -f "$PKG_DIR/po/zh_Hans/luci-app-atomdns.po" ]; then
	mkdir -p "$I18N_CONTROL_DIR" "$I18N_DATA_DIR/usr/lib/lua/luci/i18n" "$I18N_DATA_DIR/etc/uci-defaults" "$I18N_APK_CONTROL_DIR"
	cat > "$I18N_CONTROL_DIR/control" <<EOF
Package: $I18N_PKG_NAME
Version: $PKG_VERSION-r$PKG_RELEASE
Architecture: all
Maintainer: $PKG_MAINTAINER
Depends: $PKG_NAME
Source: https://github.com/NetForgeCN/luci-app-atomdns
Section: luci
Priority: optional
License: $PKG_LICENSE
Description: Simplified Chinese translation for luci-app-atomdns
EOF
	cat > "$I18N_DATA_DIR/etc/uci-defaults/$I18N_PKG_NAME" <<'EOF'
uci set luci.languages.zh_cn='简体中文 (Simplified Chinese)'
uci commit luci
EOF
	chmod 755 "$I18N_DATA_DIR/etc/uci-defaults/$I18N_PKG_NAME"
	write_postinst "$I18N_CONTROL_DIR/postinst"
	node scripts/po2lmo.mjs "$PKG_DIR/po/zh_Hans/luci-app-atomdns.po" "$I18N_DATA_DIR/usr/lib/lua/luci/i18n/atomdns.zh-cn.lmo"

	tar_create_gz_from_dir "$TMP_DIR/control.tar.gz" "$I18N_CONTROL_DIR"
	tar_create_gz_from_dir "$TMP_DIR/data.tar.gz" "$I18N_DATA_DIR"
	create_ipk "$OUT_DIR/${I18N_FILE_BASE}.ipk" "$TMP_DIR/control.tar.gz" "$TMP_DIR/data.tar.gz"

	cat > "$I18N_APK_CONTROL_DIR/.PKGINFO" <<EOF
pkgname = $I18N_PKG_NAME
pkgver = $PKG_VERSION-r$PKG_RELEASE
pkgdesc = Simplified Chinese translation for luci-app-atomdns
url = https://github.com/NetForgeCN/luci-app-atomdns
builddate = $BUILD_EPOCH
packager = $PKG_MAINTAINER
size = $(installed_size "$I18N_DATA_DIR")
arch = noarch
origin = $I18N_PKG_NAME
license = $PKG_LICENSE
depend = $PKG_NAME
EOF
	write_postinst "$I18N_APK_CONTROL_DIR/.post-install"
	cp "$I18N_APK_CONTROL_DIR/.post-install" "$I18N_APK_CONTROL_DIR/.post-upgrade"
	create_apk "$OUT_DIR/${I18N_FILE_BASE}.apk" "$I18N_APK_CONTROL_DIR" "$I18N_DATA_DIR"

	( cd "$OUT_DIR" && sha256_list \
		"${PKG_FILE_BASE}.ipk" "${PKG_FILE_BASE}.apk" \
		"${I18N_FILE_BASE}.ipk" "${I18N_FILE_BASE}.apk" ) > "$OUT_DIR/sha256sums.txt"
	printf 'Wrote %s\n' "$OUT_DIR/${I18N_FILE_BASE}.ipk"
	printf 'Wrote %s\n' "$OUT_DIR/${I18N_FILE_BASE}.apk"
else
	( cd "$OUT_DIR" && sha256_list "${PKG_FILE_BASE}.ipk" "${PKG_FILE_BASE}.apk" ) > "$OUT_DIR/sha256sums.txt"
fi

printf 'Wrote %s\n' "$OUT_DIR/sha256sums.txt"
