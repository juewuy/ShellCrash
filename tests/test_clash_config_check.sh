#!/bin/sh
# A downloaded config must have a node or a proxy provider (#1370).

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT HUP INT TERM

logger() { :; }
sleep() { :; }
. "$ROOT/scripts/starts/clash_config_check.sh"

core_config_new="$TMPDIR/clash_config.yaml"
failed=0

expect() { # accepted|rejected, name, config
    printf '%s\n' "$3" >"$core_config_new"
    #check_config exits on a bad config
    result=rejected
    (check_config; exit 0) >/dev/null 2>&1 && result=accepted
    [ "$result" = "$1" ] && return
    printf 'FAIL: %s: expected %s, got %s\n' "$2" "$1" "$result" >&2
    failed=1
}

groups='proxy-groups:
  - {name: P, type: select, url: "https://example.invalid/204", proxies: [DIRECT]}'

expect rejected 'empty flow map' "proxy-providers: {}
$groups"
expect rejected 'no entries' "proxy-providers:
$groups"
expect rejected 'commented-out entry' "proxy-providers:
  # sub: {type: http, url: 'https://example.invalid/sub'}
$groups"

expect accepted 'block entry' "proxy-providers:
  sub:
    type: http
    url: https://example.invalid/sub
$groups"
expect accepted 'flow entry' "proxy-providers: {sub: {type: http, url: 'https://example.invalid/sub'}}
$groups"
expect accepted 'entry with merged defaults' "defaults: &defaults {type: http, interval: 3600}
proxy-providers:
  sub: {<<: *defaults, \"url\": 'https://example.invalid/sub'}"
expect accepted 'node' 'proxies: [{name: node, type: socks5, server: 127.0.0.1, port: 1080}]'

exit $failed
