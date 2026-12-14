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
# file, for list and map label syntax. A `labels: !override` or `!reset` list
# replaces the base labels, so it is preceded by "<service><TAB>!replace".
# yq only emits plain data here; its select() does not filter reliably on
# sequence tags, so the tag and kind checks run in bash.
compose_labels() {
    local svc a b c
    local -A kinds=()
    while IFS=$'\t' read -r svc b c; do
        kinds["${svc}"]="${c}"
        [[ "${b}" == "!override" || "${b}" == "!reset" ]] && printf '%s\t!replace\n' "${svc}"
    done < <(yq -r '.services // {} | to_entries | .[] | .key + "\t" + (.value.labels // [] | tag) + "\t" + (.value.labels // [] | kind)' "$1")
    while IFS=$'\t' read -r svc a b; do
        if [ "${kinds["${svc}"]}" = map ]; then
            printf '%s\t%s=%s\n' "${svc}" "${a}" "${b}"
        else
            printf '%s\t%s\n' "${svc}" "${b}"
        fi
    done < <(yq -r '.services // {} | to_entries | .[] | .key as $svc | (.value.labels // []) | to_entries | .[] |
        $svc + "\t" + (.key | tostring) + "\t" + (.value | tostring)' "$1")
}

# Prints "<router><TAB><entrypoints or -><TAB><rule>" for file-provider routers
# of protocol $2 (http or tcp).
file_routers() {
    yq -r ".$2.routers // {} | to_entries | .[] |
        .key + \"\t\" + ((.value.entryPoints // []) | join(\",\") | sub(\"^\$\", \"-\")) + \"\t\" + (.value.rule // \"\")" "$1"
}

# True when monitoring router rule $1 serves host $2, request path $3 and
# method $4.
rule_serves() {
    local re='^Host\(`([^`]+)`\) && (Path|PathPrefix)\(`([^`]*)`\) && Method\(`([A-Z]+)`\)$'
    [[ "$1" =~ ${re} ]] || return 1
    [ "${BASH_REMATCH[1]}" = "$2" ] || return 1
    [ "${BASH_REMATCH[4]}" = "$4" ] || return 1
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
    local file base svc label key name router attr rule ep url host path method found entry
    local -a monitor_rules=()
    local -A labels=() routers=() tcp_routers=() checks=() enabled=() http_routers=() l4_routers=()
    for file in "$@"; do
        labels=()
        routers=()
        tcp_routers=()
        checks=()
        enabled=()
        http_routers=()
        l4_routers=()
        base="$(dirname "${file}")/compose.yaml"
        {
            if [ "${file}" != "${base}" ] && [ -f "${base}" ]; then
                compose_labels "${base}"
            fi
            compose_labels "${file}"
        } >"${BATS_TEST_TMPDIR}/labels.tsv"
        while IFS=$'\t' read -r svc label; do
            if [ "${label}" = '!replace' ]; then
                for key in "${!labels[@]}"; do
                    [[ "${key}" == "${svc}|"* ]] && unset 'labels[$key]'
                done
                continue
            fi
            name="${label%%=*}"
            # Traefik reads its label keys case-insensitively.
            [[ "${name,,}" == traefik.* ]] && name="${name,,}"
            labels["${svc}|${name}"]="${label#*=}"
        done <"${BATS_TEST_TMPDIR}/labels.tsv"

        for key in "${!labels[@]}"; do
            svc="${key%%|*}"
            name="${key#*|}"
            if [[ "${name}" =~ ^traefik\.http\.routers\.([^.]+)\. ]]; then
                routers["${svc}|${BASH_REMATCH[1]}"]=1
                http_routers["${svc}"]=1
            elif [[ "${name}" =~ ^traefik\.tcp\.routers\.([^.]+)\. ]]; then
                tcp_routers["${svc}|${BASH_REMATCH[1]}"]=1
                l4_routers["${svc}"]=1
            elif [[ "${name}" =~ ^traefik\.(tcp|udp)\. ]]; then
                l4_routers["${svc}"]=1
            elif [ "${name}" = gatus.url ]; then
                checks["${svc}"]=1
            elif [ "${name}" = traefik.enable ] && [ "${labels["${key}"],,}" = true ]; then
                enabled["${svc}"]=1
            fi
        done

        # Traefik gives an enabled container without HTTP, TCP or UDP routers an
        # implicit HTTP router on every entrypoint.
        for svc in "${!enabled[@]}"; do
            if [ -z "${http_routers["${svc}"]:-}" ] && [ -z "${l4_routers["${svc}"]:-}" ]; then
                printf '%s: service %s enables Traefik without a router, so its implicit router also attaches to monitoring\n' \
                    "${file}" "${svc}"
            fi
        done

        # A TCP router bypasses the HTTP health-path scoping entirely.
        for key in "${!tcp_routers[@]}"; do
            svc="${key%%|*}"
            router="${key#*|}"
            ep="${labels["${svc}|traefik.tcp.routers.${router}.entrypoints"]:-}"
            if [ -z "${ep}" ]; then
                printf '%s: TCP router %s has no entrypoints label, so it also attaches to monitoring\n' "${file}" "${router}"
            elif [[ ",${ep}," == *,monitoring,* ]]; then
                printf '%s: TCP router %s must not use the monitoring entrypoint\n' "${file}" "${router}"
            fi
        done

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
            method="${labels["${svc}|gatus.method"]:-GET}"
            found=false
            for entry in "${monitor_rules[@]}"; do
                [[ "${entry}" == "${file}|${svc}|"* ]] || continue
                entry="${entry#"${file}|${svc}|"}"
                if [ "${entry%%|*}" = "*" ] || rule_serves "${entry#*|}" "${host}" "${path}" "${method}"; then
                    found=true
                    break
                fi
            done
            "${found}" || printf '%s: Gatus check %s %s (Host %s) on service %s has no monitoring router for that path and method\n' \
                "${file}" "${method}" "${url}" "${host}" "${svc}"
        done
    done

    local rules_file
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
        done < <(file_routers "${rules_file}" http)
        while IFS=$'\t' read -r name ep rule; do
            if [ "${ep}" = - ]; then
                printf '%s: TCP router %s has no entryPoints, so it also attaches to monitoring\n' "${rules_file}" "${name}"
            elif [[ ",${ep}," == *,monitoring,* ]]; then
                printf '%s: TCP router %s must not use the monitoring entrypoint\n' "${rules_file}" "${name}"
            fi
        done < <(file_routers "${rules_file}" tcp)
    done

    # Static Gatus endpoints, for routers the label sidecar cannot express.
    while IFS=$'\t' read -r url host method; do
        path="$(gatus_path "${url}")"
        found=false
        for entry in "${monitor_rules[@]}"; do
            if rule_serves "${entry#*|*|*|}" "${host}" "${path}" "${method}"; then
                found=true
                break
            fi
        done
        "${found}" || printf '%s: Gatus endpoint %s %s (Host %s) has no monitoring router for that path and method\n' \
            "${gatus_config}" "${method}" "${url}" "${host}"
    done < <(yq -r '.endpoints[] | select(.url | test("^http://172\.30\.100\.6:8444")) |
        .url + "\t" + (.headers.Host // "") + "\t" + (.method // "GET")' "${gatus_config}")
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
  headonly:
    labels:
      - "traefik.http.routers.i-monitor.rule=Host(`i.example`) && Path(`/health`) && Method(`HEAD`)"
      - "traefik.http.routers.i-monitor.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444/health"
      - "gatus.headers.Host=i.example"
  implicit:
    labels:
      - "traefik.enable=true"
      - "traefik.http.services.j.loadbalancer.server.port=80"
  middlewareonly:
    labels:
      - "traefik.http.routers.k-rtr.middlewares=chain-no-auth@file"
  replaced:
    labels:
      - "traefik.http.routers.l-rtr.rule=Host(`l.example`)"
      - "traefik.http.routers.l-rtr.entrypoints=https"
  mixedcase:
    labels:
      - "traefik.http.routers.m-rtr.rule=Host(`m.example`)"
      - "traefik.http.routers.m-rtr.entrypoints=https"
      - "traefik.HTTP.Routers.extra.rule=Host(`m.example`)"
      - "Traefik.http.routers.extra.EntryPoints=monitoring"
  tcp:
    labels:
      - "traefik.enable=true"
      - "traefik.tcp.routers.n-tcp.rule=HostSNI(`*`)"
      - "traefik.tcp.routers.o-tcp.rule=HostSNI(`*`)"
      - "traefik.tcp.routers.o-tcp.entrypoints=monitoring"
EOF
    cat >"${dir}/compose.ext.yaml" <<'EOF'
---
services:
  replaced:
    labels: !override
      - "traefik.http.routers.l-rtr.rule=Host(`l-ext.example`)"
EOF
    cat >"${rules}/routers.yml" <<'EOF'
---
http:
  routers:
    open:
      rule: "Host(`g.example`)"
      service: g
tcp:
  routers:
    p-tcp:
      rule: "HostSNI(`*`)"
      service: p
    q-tcp:
      entryPoints:
        - monitoring
      rule: "HostSNI(`*`)"
      service: q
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
    [ "${#lines[@]}" -eq 16 ]
    [[ "${output}" == *"a-monitor rule must be"* ]]
    [[ "${output}" == *"b-monitor rule must be"* ]]
    [[ "${output}" == *"c-monitor rule must be"* ]]
    [[ "${output}" == *"d-monitor rule must be"* ]]
    [[ "${output}" == *"monitoring router extra rule must be"* ]]
    [[ "${output}" == *"TCP router n-tcp has no entrypoints label"* ]]
    [[ "${output}" == *"TCP router o-tcp must not use the monitoring entrypoint"* ]]
    [[ "${output}" == *"TCP router p-tcp has no entryPoints"* ]]
    [[ "${output}" == *"TCP router q-tcp must not use the monitoring entrypoint"* ]]
    [[ "${output}" == *"router e-rtr has no entrypoints label"* ]]
    [[ "${output}" == *"Gatus check GET http://172.30.100.6:8444/ (Host f.example)"* ]]
    [[ "${output}" == *"Gatus check GET http://172.30.100.6:8444/health (Host i.example)"* ]]
    [[ "${output}" == *"service implicit enables Traefik without a router"* ]]
    [[ "${output}" == *"router k-rtr has no entrypoints label"* ]]
    [[ "${output}" == *"router open has no entryPoints"* ]]
    [[ "${output}" == *"Gatus endpoint GET http://172.30.100.6:8444/portal/ (Host h.example)"* ]]

    # A replacing override drops the base entrypoints label.
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.ext.yaml"
    [ "${status}" -eq 0 ]
    printf '%s\n' "${output}"
    [[ "${output}" == *"compose.ext.yaml: router l-rtr has no entrypoints label"* ]]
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
      - "traefik.http.routers.root-monitor.rule=Host(`root.example`) && Path(`/`) && Method(`GET`)"
      - "traefik.http.routers.root-monitor.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444"
      - "gatus.headers.Host=root.example"
  head:
    labels:
      - "traefik.http.routers.head-monitor.rule=Host(`head.example`) && Path(`/ping`) && Method(`HEAD`)"
      - "traefik.http.routers.head-monitor.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444/ping"
      - "gatus.headers.Host=head.example"
      - "gatus.method=HEAD"
  swapped:
    labels:
      - "traefik.http.routers.s-rtr.rule=Host(`s.example`)"
      - "traefik.http.routers.s-rtr.entrypoints=https"
      - "traefik.http.routers.s-rtr.middlewares=chain-auth@file"
  upper:
    labels:
      - "Traefik.HTTP.Routers.Up.Rule=Host(`up.example`)"
      - "traefik.http.routers.up.EntryPoints=https"
  db:
    labels:
      - "traefik.enable=true"
      - "traefik.tcp.routers.db.rule=HostSNI(`db.example`)"
      - "traefik.tcp.routers.db.entrypoints=postgres"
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
  swapped:
    labels: !override
      - "traefik.enable=true"
      - "traefik.http.routers.s-rtr.rule=Host(`s-ext.example`)"
      - "traefik.http.routers.s-rtr.entrypoints=https"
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
    printf '%s\n' "${output}"
    [ -z "${output}" ]
}
