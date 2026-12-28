#!/bin/bash
# Prints the network exposure of every container as a JSON array, one entry
# per container and host. scripts/gha-trivy-image-scan.sh uses it to rank
# findings, and exception statements cite its tier. Policy:
# docs/ARCHITECTURE.md#exposure-tiers-and-likelihood.
#
# Each app is rendered per host with `docker compose config`, applying the
# host's compose.<host>.yaml override, as dccd deploys it. A container is
# reachable from outside the Docker host when it has a Traefik router on an
# entrypoint Traefik publishes, a published (non-loopback) port, or host
# networking. Its tier then depends on the host's reach in image-exposure.yaml
# and, on a public host, on whether every such router has an outer gate:
# Forward Auth (directly or through a chain), a Header rule, or an mTLS
# option with RequireAndVerifyClientCert. image-exposure.yaml overrides the
# derived tier where the labels do not show the real exposure.
#
# Fails closed: a host missing from image-exposure.yaml, an app that does not
# render, or an override that matches no container is an error.
#
# IMAGE_EXPOSURE_ROOT points at another repository layout (tests).

set -euo pipefail

_EXPOSURE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "${IMAGE_EXPOSURE_ROOT:-${_EXPOSURE_DIR}/..}" && pwd)"

# Run tools from this repository, so mise finds .mise.toml for any root.
tool() {
    (cd "${_EXPOSURE_DIR}" && mise exec -- "$@")
}

die() {
    printf 'image-exposure: %s\n' "$*" >&2
    exit 1
}

tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp}"' EXIT

render() {
    local out="$1" err="${tmp}/compose.err"
    shift
    local args=() file
    for file in "$@"; do
        args+=(-f "${file}")
    done
    # Unset variables only warn; secrets are decrypted at deploy time.
    if ! tool docker-cli-plugin-docker-compose "${args[@]}" --profile '*' config --format json >"${out}" 2>"${err}"; then
        cat "${err}" >&2
        die "docker compose config failed for $*"
    fi
}

[[ -f "${root}/image-exposure.yaml" ]] || die "missing ${root}/image-exposure.yaml"
tool yq -o=json '.' "${root}/image-exposure.yaml" >"${tmp}/registry.json"
tool yq -o=json '.servers | map_values(.apps // null)' "${root}/servers.yaml" >"${tmp}/servers.json"

missing="$(jq -r --slurpfile reg "${tmp}/registry.json" \
    'keys[] | select(($reg[0].hosts // {})[.] == null)' "${tmp}/servers.json")"
[[ -z "${missing}" ]] || die "servers.yaml hosts missing from image-exposure.yaml: ${missing//$'\n'/ }"

# Traefik context: entrypoint ports, Forward Auth middlewares and chains, and
# mTLS options. Which entrypoints a host publishes comes from that host's
# rendered Traefik stack below.
traefik_dir="${root}/services/traefik"
tool yq -o=json '.entryPoints // {} | map_values(.address // "")' \
    "${traefik_dir}/config/traefik.yml" >"${tmp}/entrypoints.json"
shopt -s nullglob
rule_files=("${traefik_dir}"/config/rules/*.yml "${traefik_dir}"/config/rules/*.yaml)
shopt -u nullglob
if [[ "${#rule_files[@]}" -gt 0 ]]; then
    # shellcheck disable=SC2016 # yq expression, not shell expansions.
    tool yq eval-all -o=json '. as $item ireduce ({}; . * $item)' "${rule_files[@]}" >"${tmp}/rules.json"
else
    printf '{}\n' >"${tmp}/rules.json"
fi

# Render every app on every host that runs it. A server without an apps list
# (TrueNAS mode) runs every app.
: >"${tmp}/renders.jsonl"
n=0
for compose_file in "${root}"/services/*/compose.yaml; do
    app_dir="$(dirname "${compose_file}")"
    app="$(basename "${app_dir}")"
    mapfile -t hosts < <(jq -r --arg app "${app}" \
        'to_entries[] | select(.value == null or (.value | index($app)) != null) | .key' "${tmp}/servers.json")
    for host in "${hosts[@]}"; do
        files=("${compose_file}")
        [[ ! -f "${app_dir}/compose.${host}.yaml" ]] || files+=("${app_dir}/compose.${host}.yaml")
        n=$((n + 1))
        render "${tmp}/render-${n}.json" "${files[@]}"
        jq -c --arg app "${app}" --arg host "${host}" '{app: $app, host: $host, config: .}' \
            "${tmp}/render-${n}.json" >>"${tmp}/renders.jsonl"
    done
done

# shellcheck disable=SC2016 # jq program, not shell expansions.
classify='
def tiers: ["isolated", "private", "public-gated", "public-app-auth", "public-open"];
def rank: . as $t | tiers | index($t);
def strip_provider: sub("@.*$"; "");
def csv: (. // "") | split(",") | map(gsub("\\s"; "")) | map(select(. != ""));

# Middlewares that run Forward Auth, directly or through nested chains.
def forward_auth_names($mw):
  [$mw | to_entries[] | select(.value.forwardAuth != null) | .key] as $direct
  | reduce range(0; 5) as $_ ($direct;
      . as $set
      | ($set + [$mw | to_entries[]
          | select((.value.chain.middlewares // []) | map(strip_provider)
              | any(.[]; . as $m | ($set | index($m)) != null))
          | .key]) | unique);

def routers($labels):
  [$labels | to_entries[]
    | (.key | capture("^traefik\\.(?<proto>http|tcp|udp)\\.routers\\.(?<name>[^.]+)\\.(?<attr>.+)$")) as $m
    | {proto: $m.proto, name: $m.name, attr: $m.attr, value: .value}]
  | group_by([.proto, .name])
  | map(reduce .[] as $e ({proto: .[0].proto, name: .[0].name}; .[$e.attr] = $e.value));

def gates($fa; $mtls):
  [ (if (.middlewares | csv | map(strip_provider) | any(.[]; . as $m | ($fa | index($m)) != null))
       then "forward-auth" else empty end),
    # Only a header in a plain conjunction: an alternative (||) or negation (!)
    # makes it optional. Quoted literals are removed first, so a Path value
    # that contains "Header(" is not a matcher.
    (if ((.rule // "") | gsub("`[^`]*`"; "") | gsub("\"[^\"]*\""; "")
         | test("Header(Regexp)?\\(") and (test("\\|\\||!") | not))
       then "header-secret" else empty end),
    (if (((."tls.options" // "") | strip_provider) as $o | ($mtls | index($o)) != null)
       then "mtls" else empty end) ];

($registry[0]) as $reg
| ($rules[0].http.middlewares // {}) as $mw
| forward_auth_names($mw) as $fa
| [($rules[0].tls.options // {}) | to_entries[]
    | select(.value.clientAuth.clientAuthType == "RequireAndVerifyClientCert") | .key] as $mtls
| ($entrypoints[0] | to_entries | map(.value |= sub("^.*:"; ""))) as $ep_ports
# Client entrypoints per host: those whose port the Traefik stack of that host publishes.
| ([$renders[] | select(.app == "traefik")
    | {key: .host, value: [.config.services[]?.ports[]?
        | select((.host_ip // "") | test("^(127\\.|::1$|\\[::1\\]$)") | not) | .target | tostring]}] | from_entries) as $published
| [$renders[].config.networks // {} | to_entries[] | .value
    | select(.external != true and .name != null) | {key: .name, value: (.internal == true)}]
  | from_entries as $internal

| [ $renders[] as $r
    | $reg.hosts[$r.host].reach as $reach
    | [$ep_ports[] | select(.value as $p | ($published[$r.host] // []) | index($p) != null) | .key] as $client_eps
    | ($r.config.networks // {}) as $netdefs
    | ($r.config.services // {}) | to_entries[] | .key as $svc | .value as $s
    | ($s.network_mode // "") as $nm
    | ([($s.networks // {}) | keys[] | ($netdefs[.].name // .)]) as $nets
    | [$s.ports[]? | select((.host_ip // "") | test("^(127\\.|::1$|\\[::1\\]$)") | not)
        | "\(.published // .target)/\(.protocol // "tcp")"] as $ports
    | (($s.labels // {}) | with_entries(.key |= ascii_downcase)) as $labels
    | (if $labels["traefik.enable"] == "true"
         then routers($labels) | (if length == 0 then [{proto: "http", name: "(default)"}] else . end)
         else [] end) as $routers
    | [$routers[]
        | select((.entrypoints | csv) as $eps
            | ($eps | length) == 0 or any($eps[]; . as $e | ($client_eps | index($e)) != null))
        | {name, gates: gates($fa; $mtls)}] as $client
    | ($nm == "host") as $hostnet
    | {
        app: $r.app, host: $r.host, service: $svc, image: ($s.image // ""),
        tier: (if (($client | length) == 0 and ($ports | length) == 0 and ($hostnet | not)) then "isolated"
               elif $reach == "private" then "private"
               elif ($ports | length) > 0 or $hostnet then "public-open"
               elif all($client[]; (.gates | length) > 0) then "public-gated"
               else "public-open" end),
        egress: (if $nm == "none" then "none"
                 elif $nm == "host" then "direct"
                 elif ($nets | length) == 0 or any($nets[]; ($internal[.] // false) | not) then "direct"
                 elif (($s.environment // {}) | keys | map(ascii_downcase)
                        | any(.[]; . == "https_proxy" or . == "http_proxy")) then "proxy"
                 else "none" end),
        routers: $client, ports: $ports, host_network: $hostnet,
        shares: ($nm | capture("^(service|container):(?<x>.+)$").x // null),
        source: "derived"
      }
  ] as $derived

# Overrides first. A shared network namespace (network_mode service:X) is then
# one unit: every member gets the highest tier of any member and the union of
# their routers and ports, because Traefik routes to labels on either side.
| ($reg.overrides // []) as $ovr
| def matches($o): .app == $o.app and .service == $o.service and ($o.host == null or .host == $o.host);
[ $derived[] as $e
  | ([$ovr[] as $o | select($e | matches($o)) | $o] | first) as $o
  | if $o == null then $e else $e + {tier: $o.tier, source: "override", reason: $o.reason} end
] as $tiered
| {
    containers: [ $tiered[] as $e
      | ($e.shares // $e.service) as $ns
      | [$tiered[] | select(.app == $e.app and .host == $e.host and (.shares // .service) == $ns)] as $members
      | ([$members[] | select(.service == $ns and .shares == null)] | first) as $target
      | if ($members | length) == 1 and $e.shares == null then $e
        elif $target == null then
          $e + {tier: ([$e.tier, (if $reg.hosts[$e.host].reach == "private" then "private" else "public-open" end)]
                       | max_by(rank))}
        else $e + {
          tier: ([$members[].tier] | max_by(rank)),
          egress: $target.egress,
          routers: ([$members[].routers[]] | unique),
          ports: ([$members[].ports[]] | unique),
          host_network: any($members[]; .host_network)}
        end ],
    unmatched: [ $ovr[] as $o
      | select(([$derived[] | select(matches($o))] | length) == 0)
      | "\($o.app)/\($o.service)\(if $o.host then "@" + $o.host else "" end)" ]
  }'

jq -n \
    --slurpfile registry "${tmp}/registry.json" \
    --slurpfile rules "${tmp}/rules.json" \
    --slurpfile entrypoints "${tmp}/entrypoints.json" \
    --slurpfile renders "${tmp}/renders.jsonl" \
    "${classify}" >"${tmp}/result.json"

unmatched="$(jq -r '.unmatched[]' "${tmp}/result.json")"
[[ -z "${unmatched}" ]] || die "image-exposure.yaml overrides match no container: ${unmatched//$'\n'/ }"

jq '.containers' "${tmp}/result.json"
