#!/usr/bin/env bats
# The Traefik monitoring entrypoint (:8444) has no authentication: its only
# gate is the source allowlist for the Gatus subnet. Every router on it must
# therefore match one Host, one exact health path (or a justified prefix) and
# GET or HEAD, and every Gatus check through it must hit such a router. A
# router without an entrypoints label attaches to every entrypoint, including
# monitoring, so it is rejected too. See docs/ARCHITECTURE.md
# (Gatus Internal Monitoring Entrypoint).
# shellcheck disable=SC2016

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

GATUS_MONITOR_BASE="http://172.30.100.6:8444"
MONITOR_RULE_RE='^Host\(`[^`]+`\) && (Path|PathPrefix)\(`/[^`]*`\) && Method\(`(GET|HEAD)`\)$'
HOST_ONLY_RE='^Host\(`[^`]+`\)$'

# Routers that open PRs scope separately. A pending router is checked like any
# other once it is scoped and pinned; until then it is skipped. Remove an entry
# when its PR merges.
#   traefik-monitor, traefik-rtr (svlazext): #1362
#   dozzle-monitor: #1359
PENDING_ROUTERS=" traefik-monitor traefik-rtr dozzle-monitor "

# Prints "<service><TAB><label>" for every label of every service in a Compose
# file, for list and map label syntax.
compose_labels() {
    yq -r '.services // {} | to_entries | .[] | .key as $svc | (.value.labels // []) as $l |
        (($l | select(tag == "!!map") | to_entries | .[] | $svc + "\t" + .key + "=" + (.value | tostring)),
        ($l | select(tag == "!!seq") | .[] | $svc + "\t" + .))' "$1"
}

# Prints "<router><TAB><entrypoints or -><TAB><rule>" for file-provider routers.
file_routers() {
    yq -r '.http.routers // {} | to_entries | .[] |
        .key + "\t" + ((.value.entryPoints // []) | join(",") | sub("^$", "-")) + "\t" + (.value.rule // "")' "$1"
}

# True when monitoring router rule $1 serves host $2 and request path $3.
rule_serves() {
    local re='^Host\(`([^`]+)`\) && (Path|PathPrefix)\(`([^`]*)`\)'
    [[ "$1" =~ ${re} ]] || return 1
    [ "${BASH_REMATCH[1]}" = "$2" ] || return 1
    if [ "${BASH_REMATCH[2]}" = Path ]; then
        [ "${BASH_REMATCH[3]}" = "$3" ]
    else
        [[ "$3" == "${BASH_REMATCH[3]}"* ]]
    fi
}

# Prints the path Gatus requests for monitoring URL $1 ("/" when empty).
gatus_path() {
    local path="${1#"${GATUS_MONITOR_BASE}"}"
    path="${path%%\?*}"
    printf '%s\n' "${path:-/}"
}

# Prints one line per violation. Arguments: the Gatus config file, the Traefik
# file-provider rules directory, then Compose files. An override file
# (compose.<server>.yaml) is checked merged over its sibling compose.yaml.
monitoring_violations() {
    local gatus_config="$1" rules_dir="$2"
    shift 2
    local file base svc label key value router attr rule ep url host path found entry
    local -a monitor_rules=()
    local -A labels=() routers=() checks=()
    for file in "$@"; do
        labels=()
        routers=()
        checks=()
        base="$(dirname "${file}")/compose.yaml"
        {
            if [ "${file}" != "${base}" ] && [ -f "${base}" ]; then
                compose_labels "${base}"
            fi
            compose_labels "${file}"
        } >"${BATS_TEST_TMPDIR}/labels.tsv"
        while IFS=$'\t' read -r svc label; do
            key="${label%%=*}"
            value="${label#*=}"
            labels["${svc}|${key}"]="${value}"
            if [[ "${key}" =~ ^traefik\.http\.routers\.([^.]+)\.(rule|entrypoints)$ ]]; then
                routers["${svc}|${BASH_REMATCH[1]}"]=1
            elif [ "${key}" = gatus.url ]; then
                checks["${svc}"]=1
            fi
        done <"${BATS_TEST_TMPDIR}/labels.tsv"

        for key in "${!routers[@]}"; do
            svc="${key%%|*}"
            router="${key#*|}"
            attr="${svc}|traefik.http.routers.${router}"
            rule="${labels["${attr}.rule"]:-}"
            ep="${labels["${attr}.entrypoints"]:-}"
            if [ -z "${ep}" ]; then
                [[ "${PENDING_ROUTERS}" == *" ${router} "* ]] && continue
                printf '%s: router %s has no entrypoints label, so it also attaches to monitoring\n' "${file}" "${router}"
                continue
            fi
            [[ ",${ep}," == *,monitoring,* ]] || continue
            if [[ "${rule}" =~ ${MONITOR_RULE_RE} ]]; then
                monitor_rules+=("${file}|${svc}|${router}|${rule}")
            elif [[ "${PENDING_ROUTERS}" == *" ${router} "* && "${rule}" =~ ${HOST_ONLY_RE} ]]; then
                monitor_rules+=("${file}|${svc}|*|${rule}")
            else
                printf '%s: monitoring router %s rule must be Host && Path/PathPrefix && Method(GET|HEAD): %s\n' \
                    "${file}" "${router}" "${rule}"
            fi
        done

        for svc in "${!checks[@]}"; do
            url="${labels["${svc}|gatus.url"]}"
            [ "${labels["${svc}|gatus.enabled"]:-true}" = false ] && continue
            [[ "${url}" == "${GATUS_MONITOR_BASE}"* ]] || continue
            host="${labels["${svc}|gatus.headers.Host"]:-}"
            path="$(gatus_path "${url}")"
            found=false
            for entry in "${monitor_rules[@]}"; do
                [[ "${entry}" == "${file}|${svc}|"* ]] || continue
                entry="${entry#"${file}|${svc}|"}"
                if [ "${entry%%|*}" = "*" ] || rule_serves "${entry#*|}" "${host}" "${path}"; then
                    found=true
                    break
                fi
            done
            "${found}" || printf '%s: Gatus check %s (Host %s) on service %s has no monitoring router for that path\n' \
                "${file}" "${url}" "${host}" "${svc}"
        done
    done

    local rules_file name
    for rules_file in "${rules_dir}"/*.yml "${rules_dir}"/*.yaml; do
        [ -f "${rules_file}" ] || continue
        while IFS=$'\t' read -r name ep rule; do
            if [ "${ep}" = - ]; then
                printf '%s: router %s has no entryPoints, so it also attaches to monitoring\n' "${rules_file}" "${name}"
            elif [[ ",${ep}," == *,monitoring,* ]]; then
                if [[ "${rule}" =~ ${MONITOR_RULE_RE} ]]; then
                    monitor_rules+=("${rules_file}|-|${name}|${rule}")
                else
                    printf '%s: monitoring router %s rule must be Host && Path/PathPrefix && Method(GET|HEAD): %s\n' \
                        "${rules_file}" "${name}" "${rule}"
                fi
            fi
        done < <(file_routers "${rules_file}")
    done

    # Static Gatus endpoints, for routers the label sidecar cannot express.
    while IFS=$'\t' read -r url host; do
        path="$(gatus_path "${url}")"
        found=false
        for entry in "${monitor_rules[@]}"; do
            if rule_serves "${entry#*|*|*|}" "${host}" "${path}"; then
                found=true
                break
            fi
        done
        "${found}" || printf '%s: Gatus endpoint %s (Host %s) has no monitoring router for that path\n' \
            "${gatus_config}" "${url}" "${host}"
    done < <(yq -r '.endpoints[] | select(.url | test("^http://172\.30\.100\.6:8444")) | .url + "\t" + (.headers.Host // "")' "${gatus_config}")
}

@test "monitoring routers serve only the Gatus health paths" {
    local files found
    shopt -s nullglob
    files=("${REPO_ROOT}"/services/*/compose*.yaml)
    shopt -u nullglob
    [ "${#files[@]}" -gt 20 ]
    found="$(monitoring_violations "${REPO_ROOT}/services/gatus/config/config.yaml" \
        "${REPO_ROOT}/services/traefik/config/rules" "${files[@]}")"
    if [ -n "${found}" ]; then
        printf '%s\n' "${found}"
        return 1
    fi
}

@test "unscoped, unpinned and mismatched monitoring routers are flagged" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}"
    cat >"${dir}/compose.yaml" <<'EOF'
---
services:
  hostonly:
    labels:
      - "traefik.http.routers.a-monitor.rule=Host(`a.example`)"
      - "traefik.http.routers.a-monitor.entrypoints=monitoring"
  ored:
    labels:
      - "traefik.http.routers.b-monitor.rule=Host(`b.example`) || Path(`/health`) && Method(`GET`)"
      - "traefik.http.routers.b-monitor.entrypoints=monitoring"
  post:
    labels:
      - "traefik.http.routers.c-monitor.rule=Host(`c.example`) && Path(`/health`) && Method(`POST`)"
      - "traefik.http.routers.c-monitor.entrypoints=monitoring"
  nomethod:
    labels:
      traefik.http.routers.d-monitor.rule: "Host(`d.example`) && Path(`/health`)"
      traefik.http.routers.d-monitor.entrypoints: "https,monitoring"
  noentrypoint:
    labels:
      - "traefik.http.routers.e-rtr.rule=Host(`e.example`)"
  mismatch:
    labels:
      - "traefik.http.routers.f-monitor.rule=Host(`f.example`) && Path(`/health`) && Method(`GET`)"
      - "traefik.http.routers.f-monitor.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444/"
      - "gatus.headers.Host=f.example"
EOF
    cat >"${rules}/routers.yml" <<'EOF'
---
http:
  routers:
    open:
      rule: "Host(`g.example`)"
      service: g
EOF
    cat >"${BATS_TEST_TMPDIR}/gatus.yaml" <<'EOF'
---
endpoints:
  - name: unrouted
    url: "http://172.30.100.6:8444/portal/"
    headers:
      Host: "h.example"
EOF
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    [ "${status}" -eq 0 ]
    printf '%s\n' "${output}"
    [ "${#lines[@]}" -eq 8 ]
    [[ "${output}" == *"a-monitor rule must be"* ]]
    [[ "${output}" == *"b-monitor rule must be"* ]]
    [[ "${output}" == *"c-monitor rule must be"* ]]
    [[ "${output}" == *"d-monitor rule must be"* ]]
    [[ "${output}" == *"router e-rtr has no entrypoints label"* ]]
    [[ "${output}" == *"Gatus check http://172.30.100.6:8444/ (Host f.example)"* ]]
    [[ "${output}" == *"router open has no entryPoints"* ]]
    [[ "${output}" == *"Gatus endpoint http://172.30.100.6:8444/portal/ (Host h.example)"* ]]
}

@test "scoped monitoring routers and matching Gatus checks pass" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}"
    cat >"${dir}/compose.yaml" <<'EOF'
---
services:
  app:
    labels:
      - "traefik.http.routers.app-rtr.rule=Host(`app.example`)"
      - "traefik.http.routers.app-rtr.entrypoints=https"
      - "traefik.http.routers.app-monitor.rule=Host(`app.example`) && Path(`/healthz`) && Method(`GET`)"
      - "traefik.http.routers.app-monitor.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - "gatus.headers.Host=app.example"
  root:
    labels:
      - "traefik.http.routers.root-monitor.rule=Host(`root.example`) && Path(`/`) && Method(`HEAD`)"
      - "traefik.http.routers.root-monitor.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444"
      - "gatus.headers.Host=root.example"
  external:
    labels:
      - "gatus.url=https://external.example/"
  disabled:
    labels:
      - "gatus.enabled=false"
      - "gatus.url=http://172.30.100.6:8444/"
EOF
    cat >"${dir}/compose.ext.yaml" <<'EOF'
---
services:
  app:
    labels:
      - "traefik.http.routers.app-monitor.rule=Host(`app-ext.example`) && Path(`/healthz`) && Method(`GET`)"
      - "gatus.headers.Host=app-ext.example"
EOF
    cat >"${rules}/routers.yml" <<'EOF'
---
http:
  routers:
    portal:
      entryPoints:
        - monitoring
      rule: "Host(`portal.example`) && PathPrefix(`/portal/`) && Method(`GET`)"
      service: portal
    metrics:
      entryPoints:
        - metrics
      rule: "PathPrefix(`/metrics`)"
      service: prometheus@internal
EOF
    cat >"${BATS_TEST_TMPDIR}/gatus.yaml" <<'EOF'
---
endpoints:
  - name: portal
    url: "http://172.30.100.6:8444/portal/s/default/"
    headers:
      Host: "portal.example"
  - name: external
    url: "https://external.example/"
EOF
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml" "${dir}/compose.ext.yaml"
    [ "${status}" -eq 0 ]
    [ -z "${output}" ]
}
