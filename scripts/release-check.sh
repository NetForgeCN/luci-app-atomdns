#!/bin/sh
# Verify the artifact set produced by build-atomdns-package.sh before release.
#
#   scripts/release-check.sh [VERSION [OUT_DIR]]
#
# Checks: version matches Makefile, all four packages exist, ipk/apk structure
# is sound (ar members, control metadata, binary + config paths, PKGINFO, lmo),
# and sha256sums.txt verifies every file. No network, no writes.
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

make_value() { sed -n "s/^$1:=//p" luci-app-atomdns/Makefile | head -n 1; }
MAKE_VERSION="$(make_value PKG_VERSION)"
MAKE_RELEASE="$(make_value PKG_RELEASE)"
VERSION="${1:-$MAKE_VERSION}"
OUT_DIR="${2:-dist}"
PKG_VERSION="$(printf '%s' "$VERSION" | sed 's/^v//')"
[ "$PKG_VERSION" = "$MAKE_VERSION" ] || {
	printf 'release-check: version %s does not match Makefile PKG_VERSION %s\n' "$PKG_VERSION" "$MAKE_VERSION" >&2
	exit 1
}

BASE="luci-app-atomdns_${PKG_VERSION}-r${MAKE_RELEASE}_x86_64"
I18N_BASE="luci-i18n-atomdns-zh-cn_${PKG_VERSION}-r${MAKE_RELEASE}_all"
for f in "$BASE.ipk" "$BASE.apk" "$I18N_BASE.ipk" "$I18N_BASE.apk" sha256sums.txt; do
	[ -f "$OUT_DIR/$f" ] || { printf 'release-check: missing %s\n' "$f" >&2; exit 1; }
done

command -v python3 >/dev/null 2>&1 || { echo 'release-check: python3 required' >&2; exit 1; }
if command -v shasum >/dev/null 2>&1 && ! command -v sha256sum >/dev/null 2>&1; then
	SHA="shasum -a 256"
else
	SHA="sha256sum"
fi

python3 - "$OUT_DIR" "$BASE" "$I18N_BASE" <<'PY'
import io, sys, tarfile, struct, zlib

out, base, i18n = sys.argv[1], sys.argv[2], sys.argv[3]

def ar_members(path):
    data = open(path, 'rb').read()
    assert data[:8] == b'!<arch>\n', 'not an ar archive'
    members = {}
    off = 8
    while off + 60 <= len(data):
        name = data[off:off+16].decode().strip()
        size = int(data[off+48:off+58].decode().strip())
        members[name] = data[off+60:off+60+size]
        off += 60 + size + (size % 2)
    return members

def ipk_data_tar(members):
    return tarfile.open(fileobj=io.BytesIO(members['data.tar.gz']))

def ipk_control(members):
    tf = tarfile.open(fileobj=io.BytesIO(members['control.tar.gz']))
    names = tf.getnames()
    assert 'postinst' in names, 'control missing postinst'
    f = next((n for n in names if n.endswith('control')), None)
    assert f, 'control missing control file'
    return tf.extractfile(f).read().decode()

for stem, expect_pkg, expect_arch in [(base, 'luci-app-atomdns', 'x86_64'),
                                       (i18n, 'luci-i18n-atomdns-zh-cn', 'all')]:
    m = ar_members(f'{out}/{stem}.ipk')
    assert set(['debian-binary','control.tar.gz','data.tar.gz']) <= set(m), f'{stem}: bad ar members'
    assert m['debian-binary'].strip() == b'2.0', f'{stem}: bad debian-binary'
    ctrl = ipk_control(m)
    assert f'Package: {expect_pkg}' in ctrl, f'{stem}: wrong Package'
    assert f'Architecture: {expect_arch}' in ctrl, f'{stem}: wrong Architecture'
    assert f'Version: ' in ctrl, f'{stem}: no Version'

m = ar_members(f'{out}/{base}.ipk')
names = ipk_data_tar(m).getnames()
for required in ['usr/bin/atomdns', 'etc/init.d/atomdns', 'usr/libexec/rpcd/atomdns',
                 'usr/share/luci/menu.d/luci-app-atomdns.json',
                 'usr/share/rpcd/acl.d/luci-app-atomdns.json']:
    assert required in names, f'main ipk missing {required}'
assert any(n.startswith('usr/share/atomdns/') for n in names), 'main ipk missing config bundle'

# apk: concatenated control.tar.gz + data.tar.gz, .PKGINFO carries datahash.
def apk_pkginfo(path):
    data = open(path, 'rb').read()
    dec = zlib.decompressobj(16 + zlib.MAX_WBITS)
    ctrl = dec.decompress(data)
    tf = tarfile.open(fileobj=io.BytesIO(ctrl))
    assert '.PKGINFO' in tf.getnames(), 'apk missing .PKGINFO'
    return tf.extractfile('.PKGINFO').read().decode()

for stem, expect_pkg in [(base, 'luci-app-atomdns'), (i18n, 'luci-i18n-atomdns-zh-cn')]:
    info = apk_pkginfo(f'{out}/{stem}.apk')
    assert f'pkgname = {expect_pkg}' in info, f'{stem}.apk: wrong pkgname'
    assert 'datahash = ' in info, f'{stem}.apk: missing datahash'

mi = ar_members(f'{out}/{i18n}.ipk')
lmo = [n for n in ipk_data_tar(mi).getnames() if n.endswith('.lmo')]
assert lmo, 'i18n ipk missing lmo'

print('release-check: package structure OK')
PY

( cd "$OUT_DIR" && $SHA -c sha256sums.txt >/dev/null ) || {
	echo 'release-check: sha256sums.txt verification failed' >&2; exit 1; }
printf 'release-check: all checks passed for %s in %s\n' "$VERSION" "$OUT_DIR"
