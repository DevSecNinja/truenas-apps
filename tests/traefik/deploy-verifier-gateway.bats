#!/usr/bin/env bats
# Static checks for the Renovate agent's deploy verifier pairs on the Internal
# API gateway (docs/ARCHITECTURE.md, Internal API gateway). The reader may only
# read aggregates and statuses; the publisher may only push its own Gatus
# external endpoint (security review RAS-06). Tracked files only.
# shellcheck disable=SC2016

setup() {
  REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  if [ ! -f "${REPO_ROOT}/tests/libs/bats-support/load.bash" ]; then
    bash "${REPO_ROOT}/tests/setup_libs.sh"
  fi
  load "${REPO_ROOT}/tests/libs/bats-support/load"
  load "${REPO_ROOT}/tests/libs/bats-assert/load"
  BOOTSTRAP="${REPO_ROOT}/services/_bootstrap/compose.yaml"
  TRAEFIK="${REPO_ROOT}/services/traefik/compose.yaml"
  VICTORIA="${REPO_ROOT}/services/victoria/compose.yaml"
  GATUS="${REPO_ROOT}/services/gatus/compose.yaml"
  RULES="${REPO_ROOT}/services/traefik/config/rules"
}

# router_labels FILE SERVICE ROUTER: prints the router's labels, one per line.
router_labels() {
  yq -r ".services.\"$2\".labels[] | select(test(\"^traefik.http.routers.$3[.]\"))" "$1"
}

@test "deploy verifier: both consumer networks are internal, IPv4-only /29s created by _bootstrap" {
  run yq -o=json -I=0 '.networks."api-deploy-verifier"' "${BOOTSTRAP}"
  assert_output '{"name":"api-deploy-verifier","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.168/29","ip_range":"172.30.100.168/30"}]}}'
  run yq -o=json -I=0 '.networks."api-deploy-verifier-push"' "${BOOTSTRAP}"
  assert_output '{"name":"api-deploy-verifier-push","driver":"bridge","internal":true,"enable_ipv6":false,"ipam":{"config":[{"subnet":"172.30.100.176/29","ip_range":"172.30.100.176/30"}]}}'
  # arr-egress-init creates them from a static address outside the dynamic pool.
  run yq -o=json -I=0 '.services."arr-egress-init".networks | [."api-deploy-verifier", ."api-deploy-verifier-push"]' "${BOOTSTRAP}"
  assert_output '[{"ipv4_address":"172.30.100.173"},{"ipv4_address":"172.30.100.181"}]'
}

@test "deploy verifier: Traefik joins outside the dynamic range, the push network carries only the Gatus alias" {
  run yq -o=json -I=0 '.services.traefik.networks."api-deploy-verifier"' "${TRAEFIK}"
  assert_output '{"ipv4_address":"172.30.100.174","aliases":["victoria-logs.internal-api","victoria-metrics.internal-api","gatus.internal-api"]}'
  run yq -o=json -I=0 '.services.traefik.networks."api-deploy-verifier-push"' "${TRAEFIK}"
  assert_output '{"ipv4_address":"172.30.100.182","aliases":["gatus.internal-api"]}'
  run yq -r '[.networks."api-deploy-verifier", .networks."api-deploy-verifier-push"] | map(.name + "," + (.external | tostring)) | join(" ")' "${TRAEFIK}"
  assert_output 'api-deploy-verifier,true api-deploy-verifier-push,true'
}

@test "deploy verifier: the internal-api allowlist admits both subnets" {
  run yq -r '.http.middlewares."internal-api-ipallowlist".ipAllowList.sourceRange[]' "${RULES}/middlewares.yml"
  assert_line '172.30.100.168/29'
  assert_line '172.30.100.176/29'
}

@test "deploy verifier: VictoriaLogs allows only GET stats_query from the reader" {
  run router_labels "${VICTORIA}" victoria-logs victoria-logs-api-deploy-verifier
  assert_output 'traefik.http.routers.victoria-logs-api-deploy-verifier.rule=Host(`victoria-logs.internal-api`) && ClientIP(`172.30.100.168/29`) && Method(`GET`) && Path(`/select/logsql/stats_query`)
traefik.http.routers.victoria-logs-api-deploy-verifier.entrypoints=internal-api
traefik.http.routers.victoria-logs-api-deploy-verifier.middlewares=chain-internal-api-victoria-logs@file
traefik.http.routers.victoria-logs-api-deploy-verifier.service=victoria-logs-svc
traefik.http.routers.victoria-logs-api-deploy-verifier.observability.accesslogs=true
traefik.http.routers.victoria-logs-api-deploy-verifier.observability.metrics=true'
}

@test "deploy verifier: VictoriaMetrics allows only GET instant queries from the reader" {
  run router_labels "${VICTORIA}" victoria-metrics victoria-metrics-api-deploy-verifier
  assert_output 'traefik.http.routers.victoria-metrics-api-deploy-verifier.rule=Host(`victoria-metrics.internal-api`) && ClientIP(`172.30.100.168/29`) && Method(`GET`) && Path(`/api/v1/query`)
traefik.http.routers.victoria-metrics-api-deploy-verifier.entrypoints=internal-api
traefik.http.routers.victoria-metrics-api-deploy-verifier.middlewares=chain-internal-api-victoria-metrics@file
traefik.http.routers.victoria-metrics-api-deploy-verifier.service=victoria-metrics-svc
traefik.http.routers.victoria-metrics-api-deploy-verifier.observability.accesslogs=true
traefik.http.routers.victoria-metrics-api-deploy-verifier.observability.metrics=true'
}

@test "deploy verifier: Gatus allows GET statuses from the reader and only the own push from the publisher" {
  run router_labels "${GATUS}" gatus gatus-api-deploy-verifier
  assert_output 'traefik.http.routers.gatus-api-deploy-verifier.rule=Host(`gatus.internal-api`) && ClientIP(`172.30.100.168/29`) && Method(`GET`) && Path(`/api/v1/endpoints/statuses`)
traefik.http.routers.gatus-api-deploy-verifier.entrypoints=internal-api
traefik.http.routers.gatus-api-deploy-verifier.middlewares=chain-internal-api-gatus@file
traefik.http.routers.gatus-api-deploy-verifier.service=gatus
traefik.http.routers.gatus-api-deploy-verifier.observability.accesslogs=true
traefik.http.routers.gatus-api-deploy-verifier.observability.metrics=true'
  run router_labels "${GATUS}" gatus gatus-api-deploy-verifier-push
  assert_output 'traefik.http.routers.gatus-api-deploy-verifier-push.rule=Host(`gatus.internal-api`) && ClientIP(`172.30.100.176/29`) && Method(`POST`) && Path(`/api/v1/endpoints/Renovate_deploy-verify/external`)
traefik.http.routers.gatus-api-deploy-verifier-push.entrypoints=internal-api
traefik.http.routers.gatus-api-deploy-verifier-push.middlewares=chain-internal-api-gatus@file
traefik.http.routers.gatus-api-deploy-verifier-push.service=gatus
traefik.http.routers.gatus-api-deploy-verifier-push.observability.accesslogs=true
traefik.http.routers.gatus-api-deploy-verifier-push.observability.metrics=true'
}

@test "deploy verifier: no router admits the push subnet except the Gatus push" {
  run grep -rlF '172.30.100.176/29' --include='compose*.yaml' "${REPO_ROOT}/services"
  run sort <<<"${output}"
  assert_output "${REPO_ROOT}/services/_bootstrap/compose.yaml
${REPO_ROOT}/services/gatus/compose.yaml"
  run grep -c 'ClientIP(`172.30.100.176/29`)' "${GATUS}"
  assert_output 1
}

@test "deploy verifier: the provider chains rate-limit and strip identity headers" {
  for provider in victoria-logs victoria-metrics gatus; do
    run yq -r ".http.middlewares.\"chain-internal-api-${provider}\".chain.middlewares | join(\",\")" \
      "${RULES}/middlewares-chains.yml"
    assert_output 'middlewares-encoded-characters,middlewares-strip-identity-headers,middlewares-rate-limit'
  done
}
