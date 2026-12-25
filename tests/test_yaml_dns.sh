#!/bin/sh

set -eu

test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/shellcrash-dns-test.XXXXXX")
trap 'rm -rf "$test_tmp"' EXIT

. "$(dirname "$0")/../scripts/libs/yaml_dns.sh"

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

assert_contains() {
    grep -Fq -- "$1" "$2" || fail "$1 not found in $2"
}

assert_not_contains() {
    grep -Fq -- "$1" "$2" && fail "$1 unexpectedly found in $2" || :
}

# A subscription block keeps provider-specific DNS policy and unknown fields,
# while ShellCrash-managed values still replace the subscription nameserver.
printf '%s\n' \
    'dns:' \
    '  nameserver-policy:' \
    '    "+.v51124-4.qpon": [1.1.1.1]' \
    '  fallback-filter: {geoip: true}' \
    '  fallback-filter: {geosite: true}' \
    '  nameserver: [9.9.9.9]' \
    'proxies: []' >"$test_tmp/original.yaml"
printf '%s\n' \
    'dns:' \
    '  nameserver: [223.5.5.5]' \
    '  enable: true' >"$test_tmp/managed.yaml"
yaml_dns_merge "$test_tmp/original.yaml" "$test_tmp/managed.yaml" /dev/null >"$test_tmp/block.out"
assert_contains '"+.v51124-4.qpon": [1.1.1.1]' "$test_tmp/block.out"
assert_contains 'fallback-filter: {geosite: true}' "$test_tmp/block.out"
assert_not_contains 'fallback-filter: {geoip: true}' "$test_tmp/block.out"
[ "$(grep -c '^  fallback-filter:' "$test_tmp/block.out")" = 1 ] || fail 'repeated DNS key was not reduced'
assert_contains 'nameserver: [223.5.5.5]' "$test_tmp/block.out"
assert_not_contains 'nameserver: [9.9.9.9]' "$test_tmp/block.out"
[ "$(grep -c '^dns:' "$test_tmp/block.out")" = 1 ] || fail 'block output has duplicate dns keys'

# Common one-line flow mappings are normalized before merging.
printf '%s\n' \
    'dns: {nameserver-policy: {"+.flow": [1.1.1.1]}, fallback-filter: {geoip: true}, nameserver: [9.9.9.9]}' \
    'proxies: []' >"$test_tmp/flow.yaml"
yaml_dns_merge "$test_tmp/flow.yaml" "$test_tmp/managed.yaml" /dev/null >"$test_tmp/flow.out"
assert_contains '"+.flow": [1.1.1.1]' "$test_tmp/flow.out"
assert_contains 'fallback-filter: {geoip: true}' "$test_tmp/flow.out"
[ "$(grep -c '^dns:' "$test_tmp/flow.out")" = 1 ] || fail 'flow output has duplicate dns keys'

printf '%s\n' \
    'dns: {nameserver-policy: {"+.comment": [1.1.1.1]}, fallback-filter: {geoip: true}} # trailing comment' \
    'proxies: []' >"$test_tmp/flow-comment.yaml"
yaml_dns_merge "$test_tmp/flow-comment.yaml" "$test_tmp/managed.yaml" /dev/null >"$test_tmp/flow-comment.out"
assert_contains '"+.comment": [1.1.1.1]' "$test_tmp/flow-comment.out"
assert_contains 'fallback-filter: {geoip: true}' "$test_tmp/flow-comment.out"
assert_not_contains 'fallback-filter: {geoip: true}}' "$test_tmp/flow-comment.out"

# No subscription DNS still produces the managed DNS section.
: >"$test_tmp/empty.yaml"
yaml_dns_merge "$test_tmp/empty.yaml" "$test_tmp/managed.yaml" /dev/null >"$test_tmp/empty.out"
assert_contains 'enable: true' "$test_tmp/empty.out"

# User DNS wins field-by-field and is removed from the ordinary user overlay.
printf '%s\n' \
    'dns:' \
    '  nameserver: [8.8.8.8]' \
    '  custom-user: yes' \
    'mode: Rule' >"$test_tmp/user.yaml"
yaml_dns_merge "$test_tmp/original.yaml" "$test_tmp/managed.yaml" "$test_tmp/user.yaml" >"$test_tmp/user.out"
assert_contains 'nameserver: [8.8.8.8]' "$test_tmp/user.out"
assert_contains 'custom-user: yes' "$test_tmp/user.out"
assert_not_contains 'nameserver: [223.5.5.5]' "$test_tmp/user.out"
yaml_dns_without "$test_tmp/user.yaml" >"$test_tmp/user-without.out"
assert_contains 'mode: Rule' "$test_tmp/user-without.out"
if grep -q '^dns:' "$test_tmp/user-without.out"; then
    fail 'user overlay still contains dns'
fi

# A provider template may place dns after rules. Section extraction must stop
# at that next top-level key before dns.yaml is appended.
printf '%s\n' \
    'proxy-groups: []' \
    'rule-providers:' \
    '  sample: {type: http, behavior: classical}' \
    'rules:' \
    '  - MATCH,DIRECT' \
    'dns:' \
    '  nameserver-policy: {"+.provider": [1.1.1.1]}' >"$test_tmp/provider.yaml"
yaml_top_level_section "$test_tmp/provider.yaml" '^rule' >"$test_tmp/provider-rules.out"
assert_contains 'rules:' "$test_tmp/provider-rules.out"
assert_not_contains 'dns:' "$test_tmp/provider-rules.out"
yaml_dns_extract "$test_tmp/provider.yaml" >"$test_tmp/provider-dns.out"
cat "$test_tmp/provider-rules.out" "$test_tmp/provider-dns.out" >"$test_tmp/provider-config.out"
[ "$(grep -c '^dns:' "$test_tmp/provider-config.out")" = 1 ] ||
    fail 'provider output has duplicate dns keys'

# Exercise the actual route DNS writer, including its final merge into dns.yaml.
(
    CRASHDIR="$test_tmp/crash"
    TMPDIR="$test_tmp/run"
    mkdir -p "$CRASHDIR/libs" "$CRASHDIR/yamls" "$TMPDIR"
    cp "$(dirname "$0")/../scripts/libs/yaml_dns.sh" "$CRASHDIR/libs/"
    . "$(dirname "$0")/../scripts/starts/clash_modify.sh"

    core_config="$CRASHDIR/yamls/config.yaml"
    user_config="$CRASHDIR/yamls/user.yaml"
    dns="$TMPDIR/dns.yaml"
    ipv6_dns=OFF firewall_area=1 db_port=9999 redir_mod=Redir
    ecs_subnet=OFF sniffer=OFF dns_port=1053
    fakeip4=198.18.0.0/15 fakeip6=2001:2::/64
    dns_nameserver=223.5.5.5 dns_fallback=8.8.8.8
    dns_resolver=223.5.5.5 dns_proxy_server=223.5.5.5

    render_dns() {
        crashcore=$1 dns_mod=$2 dns_protect=$3 dns_failover=$4
        rm -f "$dns"
        # The last optional clashpre check returns false for Mihomo.
        prepare_clash_base_config || :
        [ "$(grep -c '^dns:' "$dns")" = 1 ] || fail 'missing or duplicate dns'
        for key in fallback fallback-filter fallback-lazy-query; do
            [ "$(grep -c "^  $key:" "$dns")" = 1 ] || fail "missing or duplicate $key"
        done
    }

    : >"$core_config"
    render_dns meta route ON ON
    assert_contains '  fallback: [ 223.5.5.5 ]' "$dns"

    cat >"$core_config" <<'EOF'
dns:
  nameserver-policy: {"+.example.test": [1.1.1.1]}
  fallback: [9.9.9.9]
  fallback-filter: {geoip: true}
  fallback-lazy-query: false
EOF
    render_dns meta route ON ON
    assert_contains '  nameserver: [ 8.8.8.8 ]' "$dns"
    assert_contains '  fallback: [ 223.5.5.5 ]' "$dns"
    assert_contains '    geoip: false' "$dns"
    assert_contains '  fallback-lazy-query: true' "$dns"
    assert_contains '"+.example.test": [1.1.1.1]' "$dns"

    # When any gate is off, leave all subscription fallback values intact.
    check_passthrough() {
        render_dns "$@"
        assert_contains '  fallback: [9.9.9.9]' "$dns"
        assert_contains '  fallback-filter: {geoip: true}' "$dns"
        assert_contains '  fallback-lazy-query: false' "$dns"
    }
    check_passthrough meta route ON OFF
    check_passthrough meta route OFF ON
    check_passthrough meta mix ON ON
    check_passthrough clash route ON ON

    # A partial user override wins without removing the other generated fields.
    printf '%s\n' 'dns:' '  fallback: [8.8.4.4]' >"$user_config"
    render_dns meta route ON ON
    assert_contains '  fallback: [8.8.4.4]' "$dns"
    assert_contains '    geoip: false' "$dns"
    assert_contains '  fallback-lazy-query: true' "$dns"
)

# The one-click encrypted DNS preset must keep the resolver as IP literals.
assert_not_contains "dns_resolver='https://" "$(dirname "$0")/../scripts/menus/dns.sh"
assert_contains "dns_resolver='223.5.5.5, 2400:3200::1'" "$(dirname "$0")/../scripts/menus/dns.sh"

printf '%s\n' 'yaml dns tests passed'
