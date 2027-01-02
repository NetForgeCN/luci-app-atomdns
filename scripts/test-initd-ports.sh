#!/bin/sh
# Offline regression tests for apply_uci_ports in root/etc/init.d/atomdns (P3-13).
#
# The UCI port/log injection uses text-level sed replacements. These tests pin
# the fail-closed verification: expected literal form succeeds (including
# idempotent re-application), while quote/space drift — full or partial — must
# abort without touching config_custom.yaml.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/luci-app-atomdns/root/etc/init.d/atomdns"

# Stub OpenWrt runtime helpers so tests run on a normal host.
logger() { :; }
config_load() { :; }
config_get() { [ "$1" = log_file ] || eval "$1=$4"; }
config_get_bool() { eval "$1=$4"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/atomdns-initd-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
conf_dir="$TMP/atomdns"
mkdir -p "$conf_dir"
cfg="$conf_dir/config_custom.yaml"
dns_port=2053
webui_port=9099
log_file=/tmp/atomdns.log

base_cfg() {
	cat > "$cfg" <<'EOF'
# minimal config_custom.yaml fixture
log:
  file: "/tmp/mosdns.log"
api:
  http: "0.0.0.0:9099"
udp_all:
      listen: ":53"
tcp_all:
      listen: ":53"
EOF
}

assert_content() {
	grep -Fqx "  file: \"$log_file\"" "$cfg" || { echo "FAIL: $1: log line" >&2; exit 1; }
	grep -Fqx "  http: \"0.0.0.0:${webui_port}\"" "$cfg" || { echo "FAIL: $1: http line" >&2; exit 1; }
	[ "$(grep -Fc "listen: \":${dns_port}\"" "$cfg")" -eq 2 ] || { echo "FAIL: $1: listen lines" >&2; exit 1; }
}

# 1. Normal upstream form: all three replacements take effect.
base_cfg
apply_uci_ports || { echo "FAIL: normal form rejected" >&2; exit 1; }
assert_content "normal form"
! grep -Fq '/tmp/mosdns.log' "$cfg" || { echo "FAIL: old log path left" >&2; exit 1; }

# 2. Idempotent re-application (UCI values already present).
cp "$cfg" "$TMP/before"
apply_uci_ports || { echo "FAIL: idempotent re-run rejected" >&2; exit 1; }
cmp -s "$cfg" "$TMP/before" || { echo "FAIL: idempotent re-run changed file" >&2; exit 1; }

# 3. UCI dns_port equals the upstream default port (both listen lines already match).
dns_port=53
apply_uci_ports || { echo "FAIL: default-port idempotence rejected" >&2; exit 1; }
assert_content "default-port idempotence"
dns_port=2053

# 4. Custom log path.
log_file=/etc/atomdns/atomdns.log
base_cfg
apply_uci_ports || { echo "FAIL: custom log_file rejected" >&2; exit 1; }
assert_content "custom log_file"

# 5. Upstream quote drift on all target lines: fail closed, original untouched.
log_file=/tmp/atomdns.log
cat > "$cfg" <<'EOF'
log:
  file: '/tmp/mosdns.log'
api:
  http: '0.0.0.0:9099'
udp_all:
      listen: ':53'
tcp_all:
      listen: ':53'
EOF
cp "$cfg" "$TMP/before"
if apply_uci_ports; then echo "FAIL: quote drift silently accepted" >&2; exit 1; fi
cmp -s "$cfg" "$TMP/before" || { echo "FAIL: quote drift modified file" >&2; exit 1; }

# 6. Partial drift (only one of two listen lines changed): must not pass.
base_cfg
sed 's|      listen: ":53"|      listen: '\'':53'\''|' "$cfg" > "$TMP/partial"
cp "$TMP/partial" "$cfg"
cp "$cfg" "$TMP/before"
if apply_uci_ports; then echo "FAIL: partial drift silently accepted" >&2; exit 1; fi
cmp -s "$cfg" "$TMP/before" || { echo "FAIL: partial drift modified file" >&2; exit 1; }

# 7. Space drift around colon must also fail closed.
base_cfg
sed 's|listen: ":53"|listen:":53"|g' "$cfg" > "$TMP/spaces"
cp "$TMP/spaces" "$cfg"
cp "$cfg" "$TMP/before"
if apply_uci_ports; then echo "FAIL: space drift silently accepted" >&2; exit 1; fi
cmp -s "$cfg" "$TMP/before" || { echo "FAIL: space drift modified file" >&2; exit 1; }

# 8. Unsafe log_file characters are rejected before any file is written.
base_cfg
cp "$cfg" "$TMP/before"
log_file='/etc/atomdns/bad"name.log'
if load_atomdns_conf 2>/dev/null; then echo "FAIL: unsafe log_file accepted" >&2; exit 1; fi
cmp -s "$cfg" "$TMP/before" || { echo "FAIL: unsafe log_file changed config" >&2; exit 1; }

echo "ok   init.d apply_uci_ports regression tests"
