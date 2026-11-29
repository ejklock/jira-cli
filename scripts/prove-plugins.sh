#!/bin/sh
# Proves the jira plugin installs from this checkout with each harness's own CLI:
# install, assert the skill and the MCP server are listed (Pi: skill only, and no
# extension from the package, read from its RPC get_commands), uninstall.
# OpenCode is proved on 2.x through its own server: the skill list from the API and
# the plugin and MCP lines in its log (a plugin server is absent from `mcp list`).
# The OpenCode MCP check asserts the `jira-cli` server connected, so it needs `jira`
# 0.2.0 or later with the `mcp` subcommand on PATH.
# The Pi extension check sees only extensions that register a command: Pi 1.5.2
# has no command that lists loaded extensions, so one registering only tools or
# hooks passes it. Codex is asserted through its own app-server plugin/read.
# Both the Codex assertion and the Pi extension check need jq.
# Every harness command runs with its home and config variables pointing into a
# temporary directory, so no real home is read or written.
# A harness whose CLI is not on PATH is skipped. Overrides: PROVE_ROOT (the tree
# to install from), CLAUDE_BIN, CODEX_BIN, OPENCODE_BIN, PI_BIN (the real binary,
# not a wrapper that adds --profile).
set -u

root="${PROVE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
claude_bin="${CLAUDE_BIN:-claude}"
codex_bin="${CODEX_BIN:-codex}"
opencode_bin="${OPENCODE_BIN:-opencode}"
pi_bin="${PI_BIN:-pi}"

work="$(mktemp -d)"

stop_serve() {
  # The OpenCode server runs in the background of a subshell, so its pid is kept in
  # a file the exit trap of the top shell can read.
  if [ -s "${work}/serve.pid" ]; then
    kill "$(cat "${work}/serve.pid")" 2>/dev/null
    rm -f "${work}/serve.pid"
  fi
}

trap 'stop_serve; rm -rf "${work}"' EXIT
trap 'exit 130' INT TERM HUP

expect() {
  # expect <label> <pattern> <text>
  if ! printf '%s\n' "$3" | grep -q -e "$2"; then
    echo "  missing ${1}: expected /${2}/ in:" >&2
    printf '%s\n' "$3" | sed 's/^/    /' >&2
    return 1
  fi
}

expect_absent() {
  if printf '%s\n' "$3" | grep -q -e "$2"; then
    echo "  still present ${1}: /${2}/ in:" >&2
    printf '%s\n' "$3" | sed 's/^/    /' >&2
    return 1
  fi
}

strip_ansi() {
  sed 's/\x1b\[[0-9;]*m//g'
}

prove_claude() {
  home="${work}/claude"
  mkdir -p "${home}"
  export HOME="${home}" CLAUDE_CONFIG_DIR="${home}/claude" XDG_CONFIG_HOME="${home}/xdg-config" \
    XDG_DATA_HOME="${home}/xdg-data" XDG_CACHE_HOME="${home}/xdg-cache"
  "${claude_bin}" plugin marketplace add "${root}" >/dev/null 2>&1 || return 1
  "${claude_bin}" plugin install jira-cli@jira-cli >/dev/null 2>&1 || return 1
  details="$("${claude_bin}" plugin details jira-cli@jira-cli 2>&1)"
  status=0
  expect "claude skill" 'Skills (1)  jira-ticket' "${details}" || status=1
  expect "claude mcp server" 'MCP servers (1)  jira-cli' "${details}" || status=1
  "${claude_bin}" plugin uninstall jira-cli@jira-cli >/dev/null 2>&1 || status=1
  "${claude_bin}" plugin marketplace remove jira-cli >/dev/null 2>&1 || status=1
  left="$("${claude_bin}" plugin list 2>&1)"
  expect_absent "claude plugin after uninstall" 'jira-cli@jira-cli' "${left}" || status=1
  return "${status}"
}

codex_plugin_read() {
  # Prints the plugin/read response of codex app-server (JSON-RPC over stdio) for the plugin.
  responses="$( { printf '%s\n' \
    '{"id":1,"method":"initialize","params":{"clientInfo":{"name":"prove-plugins","version":"1"}}}' \
    '{"method":"initialized"}' \
    '{"id":2,"method":"plugin/read","params":{"marketplacePath":"'"${root}"'/.agents/plugins/marketplace.json","pluginName":"jira-cli"}}'
    sleep 8; } | timeout 30 "${codex_bin}" app-server 2>/dev/null)" || return 1
  printf '%s\n' "${responses}" | jq -c -R 'fromjson? | select(.id == 2 and .result != null)' | grep .
}

prove_codex() {
  home="${work}/codex"
  mkdir -p "${home}/codex"
  export HOME="${home}" CODEX_HOME="${home}/codex" XDG_CONFIG_HOME="${home}/xdg-config" \
    XDG_DATA_HOME="${home}/xdg-data" XDG_CACHE_HOME="${home}/xdg-cache"
  "${codex_bin}" plugin marketplace add "${root}" >/dev/null 2>&1 || return 1
  "${codex_bin}" plugin add jira-cli@jira-cli >/dev/null 2>&1 || return 1
  status=0
  read_out="$(codex_plugin_read)" || {
    echo "  codex app-server did not answer plugin/read (it is experimental; codex cannot be proved here)" >&2
    return 1
  }
  skills="$(printf '%s\n' "${read_out}" | jq -r '.result.plugin.skills[]?.name' 2>/dev/null)"
  expect "codex skill" '^jira-cli:jira-ticket$' "${skills}" || status=1
  maker="$(printf '%s\n' "${read_out}" | jq -r '.result.plugin.summary.interface.developerName // empty' 2>/dev/null)"
  expect "codex root manifest (developer name)" '.' "${maker}" || status=1
  servers="$(printf '%s\n' "${read_out}" | jq -r '.result.plugin.mcpServers[]?' 2>/dev/null)"
  expect "codex plugin mcp server" '^jira-cli$' "${servers}" || status=1
  mcp="$("${codex_bin}" mcp list 2>&1)"
  expect "codex mcp server" '^jira-cli  *jira  *mcp' "${mcp}" || status=1
  "${codex_bin}" plugin remove jira-cli@jira-cli >/dev/null 2>&1 || status=1
  "${codex_bin}" plugin marketplace remove jira-cli >/dev/null 2>&1 || status=1
  mcp="$("${codex_bin}" mcp list 2>&1)"
  expect_absent "codex mcp server after remove" '^jira-cli  ' "${mcp}" || status=1
  return "${status}"
}

opencode_serve_probe() {
  # opencode_serve_probe <log file> [<settled pattern>]: starts a private OpenCode
  # 2.x server on a free loopback port, waits (at most 20 s) for the pattern to show
  # in its log when one is given, prints the skill list the server answers and stops
  # only that server. 2.x lists plugin servers nowhere in `mcp list` and has no
  # `debug skill`, so the server's own API and log are what show a plugin's
  # registration.
  rm -f "$1"
  serve_out="${work}/opencode-serve.out"
  : >"${serve_out}"
  export OPENCODE_PASSWORD=prove-plugins
  "${opencode_bin}" serve --hostname 127.0.0.1 --port 0 >"${serve_out}" 2>&1 &
  serve_pid=$!
  printf '%s\n' "${serve_pid}" >"${work}/serve.pid"
  url=""
  for _ in $(seq 1 60); do
    url="$(sed -n 's/.*server listening on \(http:[^ ]*\).*/\1/p' "${serve_out}" | head -n 1)"
    [ -n "${url}" ] && break
    sleep 1
  done
  if [ -z "${url}" ]; then
    stop_serve
    wait "${serve_pid}" 2>/dev/null
    echo "  opencode serve did not start:" >&2
    sed 's/^/    /' "${serve_out}" >&2
    return 1
  fi
  # The first request boots the location and loads the plugins; ask again once the log settles.
  timeout 60 "${opencode_bin}" api --server "${url}" skill.list >/dev/null 2>&1
  if [ -n "${2:-}" ]; then
    for _ in $(seq 1 20); do
      grep -q -e "$2" "$1" 2>/dev/null && break
      sleep 1
    done
  fi
  listed="$(timeout 60 "${opencode_bin}" api --server "${url}" skill.list 2>&1)"
  stop_serve
  wait "${serve_pid}" 2>/dev/null
  printf '%s\n' "${listed}"
}

prove_opencode() {
  home="${work}/opencode"
  mkdir -p "${home}/project"
  export HOME="${home}" XDG_CONFIG_HOME="${home}/xdg-config" XDG_DATA_HOME="${home}/xdg-data" \
    XDG_CACHE_HOME="${home}/xdg-cache" XDG_STATE_HOME="${home}/xdg-state"
  cd "${home}/project" || return 1
  log="${XDG_DATA_HOME}/opencode/log/opencode.log"
  printf '{"plugin":["file://%s/packages/jira-cli-agent"]}\n' "${root}" >opencode.json
  status=0
  skills="$(opencode_serve_probe "${log}" 'mcp connected\|disabled plugin\|failed to load plugin')" || return 1
  plugin_log="$(grep -a 'jira-cli' "${log}" 2>/dev/null | cut -c1-300)"
  expect "opencode skill" '"id":"jira-ticket"' "${skills}" || status=1
  expect "opencode plugin load" 'loading plugin.*jira-cli-agent' "${plugin_log}" || status=1
  expect "opencode mcp server" 'mcp connected.*server=jira-cli' "${plugin_log}" || status=1
  expect_absent "opencode plugin load failure" 'failed to load plugin\|disabled plugin' "$(grep -a -e 'failed to load plugin' -e 'disabled plugin' "${log}" 2>/dev/null)" || status=1
  rm -f opencode.json
  skills="$(opencode_serve_probe "${log}")" || return 1
  expect_absent "opencode skill after uninstall" '"id":"jira-ticket"' "${skills}" || status=1
  expect_absent "opencode mcp server after uninstall" 'server=jira-cli' "$(grep -a 'mcp connected' "${log}" 2>/dev/null)" || status=1
  return "${status}"
}

prove_pi() {
  home="${work}/pi"
  mkdir -p "${home}/agent"
  export HOME="${home}" PI_CODING_AGENT_DIR="${home}/agent" XDG_CONFIG_HOME="${home}/xdg-config" \
    XDG_DATA_HOME="${home}/xdg-data" XDG_CACHE_HOME="${home}/xdg-cache" XDG_STATE_HOME="${home}/xdg-state"
  cd "${root}" || return 1
  "${pi_bin}" install "${root}/packages/jira-cli-agent" >/dev/null 2>&1 || return 1
  status=0
  listed="$("${pi_bin}" list 2>&1)"
  expect "pi package" 'packages/jira-cli-agent' "${listed}" || status=1
  commands="$(printf '{"type":"get_commands"}\n' | timeout 60 "${pi_bin}" --mode rpc --offline 2>&1)"
  expect "pi skill" 'skill:jira-ticket' "${commands}" || status=1
  extensions="$(printf '%s\n' "${commands}" | grep '^{"type":"response"' | jq -r '.data.commands[] | select(.source == "extension" and (.sourceInfo.path | contains("jira-cli-agent"))) | .name')"
  expect_absent "pi extension from the package" '.' "${extensions}" || status=1
  "${pi_bin}" remove "${root}/packages/jira-cli-agent" >/dev/null 2>&1 || status=1
  listed="$("${pi_bin}" list 2>&1)"
  expect_absent "pi package after remove" 'packages/jira-cli-agent' "${listed}" || status=1
  return "${status}"
}

failed=0

run_harness() {
  # run_harness <name> <binary> <prove function>
  if ! command -v "$2" >/dev/null 2>&1; then
    echo "skip ${1}: ${2} is not on PATH"
    return 0
  fi
  if ("$3"); then
    echo "ok ${1}"
  else
    echo "FAIL ${1}" >&2
    failed=1
  fi
}

run_harness claude "${claude_bin}" prove_claude
run_harness codex "${codex_bin}" prove_codex
run_harness opencode "${opencode_bin}" prove_opencode
run_harness pi "${pi_bin}" prove_pi

exit "${failed}"
