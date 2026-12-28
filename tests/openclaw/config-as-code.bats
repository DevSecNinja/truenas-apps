#!/usr/bin/env bats
# Agent and MCP configuration as code for OpenClaw (services/openclaw/README.md,
# "Agent and MCP Configuration as Code"): compose wiring, the one-time
# migration filter, the pre-start check and the tracked security policy.
# Tracked files only; the end-to-end run is described in that README.
# shellcheck disable=SC2016

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  OPENCLAW="${REPO_ROOT}/services/openclaw/compose.yaml"
  CONFIG_DIR="${REPO_ROOT}/services/openclaw/config"
  CHECK="${REPO_ROOT}/services/openclaw/config-check/check.mjs"
  MIGRATE="${REPO_ROOT}/services/openclaw/config-check/migrate.jq"
}

# Prints a tracked JSON5 file as JSON. The files are object literals, so Node
# evaluates them directly; they are repository content, not input.
json5() {
  node -e 'const t=require("fs").readFileSync(process.argv[1],"utf8");process.stdout.write(JSON.stringify(new Function(`return (${t})`)()))' "$1"
}

@test "the gateway includes the read-only config and depends on a required config check" {
  run yq -r '.services.openclaw.volumes[] | select(test("openclaw-config"))' "${OPENCLAW}"
  assert_output './config:/opt/openclaw-config:ro'
  run yq -r '.services.openclaw.environment[] | select(test("^OPENCLAW_INCLUDE_ROOTS="))' "${OPENCLAW}"
  assert_output 'OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config'
  run yq -o=json -I=0 '.services.openclaw.depends_on."openclaw-config-check"' "${OPENCLAW}"
  assert_output '{"condition":"service_completed_successfully"}'
  run yq -r '.services.openclaw.labels[] | select(test("^config\\.watch="))' "${OPENCLAW}"
  assert_output 'config.watch=config,config-check,karakeep-mcp,trek-mcp'
}

@test "the config check runs offline with the gateway image and a read-only ./data" {
  run yq -r '.services."openclaw-config-check".image == .services.openclaw.image' "${OPENCLAW}"
  assert_output true
  run yq -o=json -I=0 '.services."openclaw-config-check" | [.user, .network_mode, .read_only, .restart, .entrypoint, .volumes, .tmpfs]' "${OPENCLAW}"
  assert_output '["3127:3127","none",true,"no",["node","/opt/openclaw-config-check/check.mjs"],["./data:/opt/openclaw-data:ro","./config:/opt/openclaw-config:ro","./config-check:/opt/openclaw-config-check:ro"],["/tmp"]]'
  run yq -r '.services."openclaw-config-check".environment | join(",")' "${OPENCLAW}"
  assert_output 'HOME=/tmp/openclaw-check,XDG_CACHE_HOME=/tmp/.cache,OPENCLAW_INCLUDE_ROOTS=/opt/openclaw-config'
}

@test "the migration filter and the check manage the same paths, and every target exists" {
  local migrate
  migrate="$(jq -n -r -f "${MIGRATE}" | jq -r '. as $c | paths(type == "object" and has("$include")) as $p | "\($p | join(".")) \($c | getpath($p) | ."$include" | sub("^/opt/openclaw-config/"; ""))"' | sort)"
  [ "$(wc -l <<<"${migrate}")" -eq 8 ] || fail "expected 8 includes, got: ${migrate}"
  run node -e 'const s=require("fs").readFileSync(process.argv[1],"utf8");const m=s.match(/const INCLUDES = (\{[\s\S]*?\});/);const o=new Function(`return (${m[1]})`)();for(const[k,v]of Object.entries(o))console.log(`${k} ${v}`)' "${CHECK}"
  assert_success
  assert_equal "$(sort <<<"${output}")" "${migrate}"
  local target
  while read -r _ target; do
    [ -f "${CONFIG_DIR}/${target}" ] || fail "missing ${CONFIG_DIR}/${target}"
  done <<<"${migrate}"
}

@test "the migration filter replaces only the managed paths and is idempotent" {
  local fixture='{"meta":{"lastTouchedVersion":"2026.12.10"},"gateway":{"mode":"local","trustedProxies":["172.30.100.30"]},"bindings":[{"agentId":"home-assistant","match":{"channel":"x"}}],"tools":{"agentToAgent":{"enabled":true},"web":{"fetch":{"enabled":true}}},"agents":{"ownership":"explicit","defaults":{"model":{"primary":"a/b"},"systemAgent":{"agentId":"other"}},"entries":{"main":{"model":"m","tools":{"deny":[]}},"home-assistant":{"description":"Read-only home insights","identity":{"name":"Home Assistant"},"tools":{"allow":["x"]}},"karakeep":{"workspace":"~/.openclaw/workspace-karakeep","tools":{}}}},"mcp":{"servers":{"homeassistant":{"url":"http://home-assistant:8123/api/mcp"}}}}'
  run jq -c -f "${MIGRATE}" <<<"${fixture}"
  assert_success
  local once="${output}"
  run jq -c -f "${MIGRATE}" <<<"${once}"
  assert_output "${once}"
  run jq -c '[.meta, .gateway, .bindings, .tools.web, .agents.defaults.model, .agents.entries.main.model]' <<<"${once}"
  assert_output '[{"lastTouchedVersion":"2026.12.10"},{"mode":"local","trustedProxies":["172.30.100.30"]},[{"agentId":"home-assistant","match":{"channel":"x"}}],{"fetch":{"enabled":true}},{"primary":"a/b"},"m"]'
  run jq -c '[.mcp.servers, .agents.entries."home-assistant", .agents.entries.karakeep, .agents.entries.trek, .agents.entries.main.tools, .agents.ownership]' <<<"${once}"
  assert_output '[{"$include":"/opt/openclaw-config/mcp-servers.json5"},{"$include":"/opt/openclaw-config/agents/home-assistant.json5"},{"$include":"/opt/openclaw-config/agents/karakeep.json5"},{"$include":"/opt/openclaw-config/agents/trek.json5"},{"$include":"/opt/openclaw-config/agents/main-tools.json5"},"explicit"]'
}

@test "the home-assistant and karakeep agents include their unchanged tool policy files" {
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/home-assistant.json5' | jq -c '[.tools, .workspace, .agentDir]'; json5 '${CONFIG_DIR}/agents/karakeep.json5' | jq -c '[.tools, has(\"workspace\"), has(\"agentDir\")]'"
  assert_output '[{"$include":"./home-assistant-tools.json5"},"~/.openclaw/workspace-ha","~/.openclaw/agents/home-assistant/agent"]
[{"$include":"./karakeep-tools.json5"},false,false]'
}

@test "each integration agent has a profile within OpenClaw's limits" {
  local agent
  for agent in home-assistant karakeep trek; do
    run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/${agent}.json5' | jq -e '(.identity | (.name | length) > 0 and (.name | length) <= 50 and (.emoji | length) > 0 and (.theme | length) > 0) and (.description | length) > 0 and (.recommendedPrompts | length) >= 2 and (.recommendedPrompts | length) <= 3 and all(.recommendedPrompts[]; length <= 128)'"
    assert_success
  done
  run bash -c "$(declare -f json5); for a in home-assistant karakeep trek; do json5 '${CONFIG_DIR}/agents/'\$a.json5 | jq -r '.identity.name + \" | \" + .description'; done"
  assert_output 'Home Assistant | Read-only home insights
Karakeep | Read-only search of your saved bookmarks
TREK | Read-only trips and flights'
}

@test "each avatar is the tracked logo file as a data URI" {
  local agent file mime
  for agent in home-assistant karakeep trek; do
    file="$(find "${CONFIG_DIR}/avatars" -name "${agent}.*")"
    case "${file}" in
    *.png) mime=image/png ;;
    *.svg) mime=image/svg+xml ;;
    *) fail "no avatar file for ${agent}" ;;
    esac
    run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/${agent}.json5' | jq -r '.identity.avatar'"
    assert_output "data:${mime};base64,$(base64 -w0 "${file}")"
  done
}

@test "the Karakeep avatar is the colour-scheme aware glyph, white in dark mode" {
  run grep -c 'prefers-color-scheme: dark' "${CONFIG_DIR}/avatars/karakeep.svg"
  assert_output "1"
  run grep -A2 'prefers-color-scheme: dark' "${CONFIG_DIR}/avatars/karakeep.svg"
  assert_output --partial 'fill: #ffffff'
}

@test "every bundled logo ships with its upstream licence text" {
  run grep -c 'Apache License' "${CONFIG_DIR}/avatars/LICENSE.home-assistant-frontend.txt"
  [ "${output}" -ge 1 ] || fail "Apache-2.0 text missing for home-assistant.png"
  local agent
  for agent in karakeep trek; do
    run grep -c 'GNU AFFERO GENERAL PUBLIC LICENSE' "${CONFIG_DIR}/avatars/LICENSE.${agent}.txt"
    [ "${output}" -ge 1 ] || fail "AGPL-3.0 text missing for ${agent}"
  done
  run bash -c "find '${CONFIG_DIR}/avatars' -type f ! -name 'LICENSE.*' -printf '%f\n' | sort"
  assert_output 'home-assistant.png
karakeep.svg
trek.svg'
}

@test "main denies every integration's tools and the tools that could read its environment" {
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/main-tools.json5' | jq -c '.deny | sort'"
  assert_output '["gateway","group:automation","group:fs","group:runtime","homeassistant__*","karakeep__*","secrets","terminal","trek__*"]'
}

@test "each MCP server's toolFilter matches its agent's allow list" {
  local servers
  servers="$(json5 "${CONFIG_DIR}/mcp-servers.json5")"
  run jq -r 'keys | join(",")' <<<"${servers}"
  assert_output 'homeassistant,karakeep,trek'
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/trek.json5' | jq -c '[.identity.name, .description, (.tools.allow | sort)]'"
  assert_output "$(jq -c '["TREK", "Read-only trips and flights", (.trek.toolFilter.include | map("trek__" + .) | sort)]' <<<"${servers}")"
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/karakeep-tools.json5' | jq -c '.allow | sort'"
  assert_output "$(jq -c '.karakeep.toolFilter.include | map("karakeep__" + .) | sort' <<<"${servers}")"
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/home-assistant-tools.json5' | jq -c '.allow | sort'"
  assert_output "$(jq -c '.homeassistant.toolFilter.include | map("homeassistant__" + .) | sort' <<<"${servers}")"
}

@test "each integration agent denies the other MCP servers, so OpenClaw starts only its own" {
  local servers agent server file filter other
  servers="$(json5 "${CONFIG_DIR}/mcp-servers.json5" | jq -r 'keys[]')"
  for agent in home-assistant:homeassistant:agents/home-assistant-tools.json5:.deny karakeep:karakeep:agents/karakeep-tools.json5:.deny trek:trek:agents/trek.json5:.tools.deny; do
    IFS=: read -r _ server file filter <<<"${agent}"
    run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/${file}' | jq -r '${filter}[]'"
    assert_success
    for other in ${servers}; do
      if [[ "${other}" == "${server}" ]]; then
        refute_line "${other}__*"
      else
        assert_line "${other}__*"
      fi
    done
  done
}
@test "secrets stay environment references and the integration agents deny web, exec and file tools" {
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/mcp-servers.json5' | jq -c '[.homeassistant.headers.Authorization, .karakeep.env.KARAKEEP_API_KEY, .trek.env.TREK_CLIENT_ID, .trek.env.TREK_CLIENT_SECRET]'"
  assert_output '["Bearer ${HOME_ASSISTANT_TOKEN}","${KARAKEEP_API_KEY}","${TREK_CLIENT_ID}","${TREK_CLIENT_SECRET}"]'
  local file
  for file in agents/home-assistant-tools.json5 agents/karakeep-tools.json5; do
    run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/${file}' | jq -r '[\"group:web\",\"group:ui\",\"group:runtime\",\"group:fs\",\"group:automation\",\"group:messaging\"] - .deny | length'"
    assert_output 0
  done
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/agents/trek.json5' | jq -r '[\"group:web\",\"group:ui\",\"group:runtime\",\"group:fs\",\"group:automation\",\"group:messaging\"] - .tools.deny | length'"
  assert_output 0
  run bash -c "$(declare -f json5); json5 '${CONFIG_DIR}/policy/agent-to-agent.json5'; json5 '${CONFIG_DIR}/policy/sessions.json5'; json5 '${CONFIG_DIR}/policy/system-agent.json5'"
  assert_output '{"enabled":false}{"visibility":"self"}{"agentId":"main"}'
}

# Runs check.mjs against a stub OpenClaw app dir: a JSON5 stand-in that also
# accepts comments and a `config validate --json` stub that reports valid. The
# MCP variables are cleared; extra arguments are env assignments for the check.
run_check() {
  local app="${BATS_TEST_TMPDIR}/app"
  mkdir -p "${app}/node_modules/json5" "${app}/dist"
  printf '%s\n' 'module.exports = { parse: (t) => new Function(`return (\n${t}\n)`)() };' >"${app}/node_modules/json5/index.js"
  printf '%s\n' 'console.log(JSON.stringify({ valid: true, warnings: [] }));' >"${app}/dist/index.js"
  printf '%s\n' "$1" >"${BATS_TEST_TMPDIR}/openclaw.json"
  run env -u HOME_ASSISTANT_TOKEN -u KARAKEEP_API_KEY -u TREK_CLIENT_ID -u TREK_CLIENT_SECRET \
    HOME="${BATS_TEST_TMPDIR}/home" OPENCLAW_CHECK_APP_DIR="${app}" \
    OPENCLAW_CHECK_SOURCE="${BATS_TEST_TMPDIR}/openclaw.json" \
    OPENCLAW_CHECK_TRACKED_SERVERS="${CONFIG_DIR}/mcp-servers.json5" "${@:2}" node "${CHECK}"
}

@test "the config check only warns before the migration when no MCP secret is set" {
  run_check '{ agents: { entries: { main: { tools: { deny: [] } } } } } // not migrated, JSON5' TREK_CLIENT_ID=
  assert_success
  assert_output --partial 'does not include the tracked agent and MCP config yet and no MCP secret is set'
}

@test "the config check fails closed before the migration when an MCP secret is set" {
  run_check '{ agents: { entries: { main: { tools: { deny: [] } } } } }' TREK_CLIENT_SECRET=s3cr3t-value KARAKEEP_API_KEY=k
  assert_failure
  assert_output --partial 'FAILED, Compose will not start the gateway'
  assert_output --partial 'but MCP secrets are set (KARAKEEP_API_KEY, TREK_CLIENT_SECRET)'
  refute_output --partial 's3cr3t-value'
}

@test "the config check passes once every pointer is wired in" {
  run_check "$(jq -n -c -f "${MIGRATE}" | jq -c '.gateway.mode = "local"')"
  assert_success
  assert_output --partial 'OK (8 of 8 managed includes'
}

@test "the config check fails when a baseline or existing-agent pointer is missing after the migration" {
  local migrated
  migrated="$(jq -n -c -f "${MIGRATE}")"
  run_check "$(jq -c 'del(.agents.entries.main.tools)' <<<"${migrated}")"
  assert_failure
  assert_output --partial 'agents.entries.main.tools must be'
  run_check "$(jq -c 'del(.tools.agentToAgent) | del(.tools.sessions)' <<<"${migrated}")"
  assert_failure
  assert_output --partial 'tools.agentToAgent must be'
  assert_output --partial 'tools.sessions must be'
  run_check "$(jq -c '.agents.entries.karakeep = {"workspace": "w", "tools": {"allow": ["karakeep__get-bookmark"]}}' <<<"${migrated}")"
  assert_failure
  assert_output --partial 'agents.entries.karakeep must be exactly'
  run_check "$(jq -c '.mcp.servers = {}' <<<"${migrated}")"
  assert_failure
  assert_output --partial 'mcp.servers must be exactly'
}

@test "the config check only warns for the tools-only pointers of the first migration" {
  local legacy
  legacy="$(jq -n -c -f "${MIGRATE}" | jq -c '.agents.entries."home-assistant" = {"workspace": "w", "identity": {"name": "Home Assistant"}, "tools": {"$include": "/opt/openclaw-config/agents/home-assistant-tools.json5"}} | .agents.entries.karakeep = {"tools": {"$include": "/opt/openclaw-config/agents/karakeep-tools.json5"}}')"
  run_check "${legacy}"
  assert_success
  assert_output --partial 'only the tools are included, rerun the migration (README) to apply the tracked agent profile: agents.entries.home-assistant, agents.entries.karakeep'
  assert_output --partial 'OK (6 of 8 managed includes'
  run_check "$(jq -c '.agents.entries.karakeep.tools."$include" = "/opt/openclaw-config/agents/main-tools.json5"' <<<"${legacy}")"
  assert_failure
  assert_output --partial 'agents.entries.karakeep must be exactly'
}

@test "the config check only warns for a tracked agent that does not exist yet" {
  run_check "$(jq -n -c -f "${MIGRATE}" | jq -c 'del(.agents.entries.trek)')"
  assert_success
  assert_output --partial 'not wired in yet, rerun the migration (README): agents.entries.trek'
}

@test "a non-canonical include of the tracked config does not get the pre-migration exemption" {
  run_check '{ mcp: { servers: { $include: ["/opt/openclaw-config/mcp-servers.json5"] } }, agents: { entries: { main: {} } } }'
  assert_failure
  assert_output --partial 'mcp.servers must be exactly'
  assert_output --partial 'agents.entries.main.tools must be'
}

@test "a relative include of the tracked config does not get the pre-migration exemption" {
  run_check '{ mcp: { servers: { $include: "../../../opt/openclaw-config/mcp-servers.json5" } } }'
  assert_failure
  assert_output --partial 'mcp.servers must be exactly'
  assert_output --partial 'agents.entries.main.tools must be'
}