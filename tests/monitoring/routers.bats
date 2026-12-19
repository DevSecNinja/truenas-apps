#!/usr/bin/env bats
# The Traefik monitoring entrypoint (:8444) has no authentication: its only
# gate is the source allowlist for the Gatus subnet. Every router on it must
# therefore match one Host, one exact health path and GET or HEAD, and every
# Gatus check through it must hit such a router. A router without entrypoints
# attaches to every entrypoint, including monitoring, so it is rejected too.
# See docs/ARCHITECTURE.md (Gatus Internal Monitoring Entrypoint).
#
# Coverage: Gatus resolves hostnames through Docker DNS, which lacks
# internal-only records, and gatus-sidecar gives label-less containers no
# alerts. Every service with an HTTP router must therefore probe this
# entrypoint and declare alerts, or opt out with gatus.enabled=false.
# shellcheck disable=SC2016

bats_require_minimum_version 1.5.0

setup() {
    load '../libs/bats-support/load'
    load '../libs/bats-assert/load'
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
}

GATUS_MONITOR_BASE="http://172.30.100.6:8444"
EXACT_RULE_RE='^Host\(`[^`]+`\) && Path\(`/[^`]*`\) && Method\(`(GET|HEAD)`\)$'
PREFIX_RULE_RE='^Host\(`[^`]+`\) && PathPrefix\(`(/[^`]*)`\) && Method\(`(GET|HEAD)`\)$'

# Monitoring routers allowed to use PathPrefix because the health check has no
# fixed path. Add "<router>" here with a comment giving the reason. A prefix of
# "/" is never allowed. None today.
PREFIX_ROUTERS=" "

# "<service directory>/<service>" entries exempt from the coverage check, each
# with a tracking issue.
COVERAGE_ALLOWLIST=(
    "open-archiver/open-archiver" # https://github.com/DevSecNinja/truenas-apps/issues/1222
)

# Prints "<service><TAB><label>" for every label of every service in a Compose
# file, for list and map label syntax. A `labels: !override` or `!reset` list
# replaces the base labels, so it is preceded by "<service><TAB>!replace".
# yq only emits plain data here; its select() does not filter reliably on
# sequence tags, so the tag and kind checks run in bash.
compose_labels() {
    local svc a b c heads entries
    local -A kinds=() seen=()
    heads="$(yq -r '.services // {} | to_entries | .[] |
        .key + "\t" + (.value.labels // [] | tag) + "\t" + (.value.labels // [] | kind)' "$1")" || return 1
    entries="$(yq -r '.services // {} | to_entries | .[] | .key as $svc | (.value.labels // []) | to_entries | .[] |
        $svc + "\t" + (.key | tostring) + "\t" + (.value | tostring)' "$1")" || return 1
    while IFS=$'\t' read -r svc b c; do
        [ -n "${svc}" ] || continue
        kinds["${svc}"]="${c}"
        if [[ "${b}" == "!override" || "${b}" == "!reset" ]]; then
            printf '%s\t!replace\n' "${svc}"
        fi
    done <<<"${heads}"
    while IFS=$'\t' read -r svc a b; do
        [ -n "${svc}" ] || continue
        if [ "${kinds["${svc}"]}" = map ]; then
            b="${a}=${b}"
        elif [[ "${b}" != *=* ]]; then
            # Compose turns a list label without "=" into an empty value.
            b="${b}="
        fi
        # Compose keeps the last of duplicate keys; a duplicate is ambiguous.
        if [ -n "${seen["${svc}|${b%%=*}"]:-}" ]; then
            printf '%s\t!dup=%s\n' "${svc}" "${b%%=*}"
        fi
        seen["${svc}|${b%%=*}"]=1
        printf '%s\t%s\n' "${svc}" "${b}"
    done <<<"${entries}"
}

# Prints "<router><TAB><entrypoints or -><TAB><rule>" for file-provider routers
# of protocol $2 (http or tcp).
file_routers() {
    yq -r ".$2.routers // {} | to_entries | .[] |
        .key + \"\t\" + ((.value.entryPoints // []) | join(\",\") | sub(\"^\$\", \"-\")) + \"\t\" + (.value.rule // \"\")" "$1"
}

# Prints why monitoring router $1 with rule $2 is not scoped, or nothing.
rule_problem() {
    if [[ "$2" =~ ${EXACT_RULE_RE} ]]; then
        return 0
    elif [[ "$2" =~ ${PREFIX_RULE_RE} ]]; then
        if [ "${BASH_REMATCH[1]}" = / ]; then
            printf 'PathPrefix(`/`) matches every path'
        elif [[ "${PREFIX_ROUTERS}" != *" $1 "* ]]; then
            printf 'PathPrefix needs a reviewed PREFIX_ROUTERS entry'
        fi
    else
        printf 'rule must be Host && Path && Method(GET|HEAD)'
    fi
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

# Prints the base Compose file that override $1 (compose.<server>.yaml) is
# applied over, using the names dccd.sh deploys. Prints nothing for a base file.
override_base() {
    local dir name candidate
    dir="$(dirname "$1")"
    name="$(basename "$1")"
    [[ "${name}" == compose.*.yaml ]] || return 0
    for candidate in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
        if [ -f "${dir}/${candidate}" ]; then
            printf '%s\n' "${dir}/${candidate}"
            return 0
        fi
    done
}

# Prints every Compose file dccd.sh deploys under $1, plus server overrides.
compose_files() {
    local out
    out="$(find "$1" \( -name data -o -name backups \) -prune -o -type f \( -name compose.yaml -o -name compose.yml \
        -o -name docker-compose.yaml -o -name docker-compose.yml -o -name 'compose.*.yaml' \) -print)" || return 1
    [ -n "${out}" ] || return 0
    sort <<<"${out}"
}

# Prints a violation for each service in Compose file $1 that inherits labels
# through `extends`. The guard does not resolve inherited labels, so it fails
# closed instead of skipping routers it cannot see. Fails when a file cannot
# be read.
inherited_labels() {
    local out svc tag kind ref target file next shown found broken depth count exists
    local -A visited=()
    out="$(yq -r '.services // {} | to_entries | .[] | .key' "$1")" || return 1
    while IFS= read -r svc; do
        [ -n "${svc}" ] || continue
        # Follow the whole chain: Compose merges labels from every hop.
        file="$1"
        target="${svc}"
        shown=""
        found=false
        broken=false
        visited=(["${file}|${target}"]=1)
        for depth in 1 2 3 4 5 6 7 8 9 10 11; do
            if [ "${depth}" -eq 11 ]; then
                broken=true
                break
            fi
            # "|" keeps empty fields; a tab IFS would merge them.
            IFS='|' read -r tag kind ref next < <(SVC="${target}" yq -r '.services[strenv(SVC)].extends as $e |
                ($e | tag) + "|" + ($e | kind) + "|" + ($e.file // "") + "|" + ($e.service // "")' "${file}") || return 1
            # A missing or null extends ends the chain; yq reports null as a scalar.
            [ "${tag}" = '!!null' ] && break
            case "${kind}" in
            scalar) next="$(SVC="${target}" yq -r '.services[strenv(SVC)].extends' "${file}")" || return 1 ;;
            map) ;;
            *) break ;;
            esac
            if [ -z "${next}" ]; then
                broken=true
                break
            fi
            if [ -n "${ref}" ]; then
                file="$(dirname "${file}")/${ref}"
                [ -f "${file}" ] || return 1
                shown="${shown:+${shown} -> }${ref}"
            else
                shown="${shown:+${shown} -> }service ${next}"
            fi
            target="${next}"
            if [ -n "${visited["${file}|${target}"]:-}" ]; then
                broken=true
                break
            fi
            visited["${file}|${target}"]=1
            exists="$(SVC="${target}" yq -r '.services | has(strenv(SVC))' "${file}")" || return 1
            if [ "${exists}" != true ]; then
                broken=true
                break
            fi
            count="$(SVC="${target}" yq -r '.services[strenv(SVC)].labels // [] | length' "${file}")" || return 1
            [ "${count}" != 0 ] && found=true
        done
        if "${broken}"; then
            printf '%s: service %s has an extends chain that cannot be resolved (%s); fix it\n' "$1" "${svc}" "${shown}"
        elif "${found}"; then
            printf '%s: service %s inherits labels through extends (%s), which this guard cannot check; declare them locally\n' \
                "$1" "${svc}" "${shown}"
        fi
    done <<<"${out}"
}

# Prints one line per violation and fails when a file cannot be read.
# Arguments: the Gatus config file, the Traefik file-provider rules directory,
# then Compose files. An override file (compose.<server>.yaml) is checked
# merged over its sibling compose.yaml.
monitoring_violations() {
    local gatus_config="$1" rules_dir="$2"
    shift 2
    local file base svc label key name router attr rule ep url host path method found entry problem out
    local -a monitor_rules=()
    local -A labels=() routers=() tcp_routers=() checks=() enabled=() http_any=() l4_any=() used=()
    for file in "$@"; do
        labels=()
        routers=()
        tcp_routers=()
        checks=()
        enabled=()
        http_any=()
        l4_any=()
        base="$(override_base "${file}")"
        : >"${BATS_TEST_TMPDIR}/labels.tsv"
        if [ -n "${base}" ]; then
            compose_labels "${base}" >>"${BATS_TEST_TMPDIR}/labels.tsv" || return 1
        fi
        compose_labels "${file}" >>"${BATS_TEST_TMPDIR}/labels.tsv" || return 1
        inherited_labels "${file}" || return 1
        while IFS=$'\t' read -r svc label; do
            if [ "${label}" = '!replace' ]; then
                for key in "${!labels[@]}"; do
                    [[ "${key}" == "${svc}|"* ]] && unset 'labels[$key]'
                done
                continue
            fi
            if [[ "${label}" == '!dup='* ]]; then
                printf '%s: service %s label %s is set more than once; keep one\n' "${file}" "${svc}" "${label#!dup=}"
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
            elif [[ "${name}" =~ ^traefik\.tcp\.routers\.([^.]+)\. ]]; then
                tcp_routers["${svc}|${BASH_REMATCH[1]}"]=1
            elif [ "${name}" = gatus.url ]; then
                checks["${svc}"]=1
            elif [ "${name}" = traefik.enable ]; then
                if [[ "${labels["${key}"]}" == *'$'* ]]; then
                    printf '%s: service %s sets traefik.enable through interpolation (%s); set it literally\n' \
                        "${file}" "${svc}" "${labels["${key}"]}"
                else
                    # Traefik parses booleans like Go's strconv.ParseBool.
                    case "${labels["${key}"]}" in
                    1 | t | T | TRUE | true | True) enabled["${svc}"]=1 ;;
                    0 | f | F | FALSE | false | False) ;;
                    *)
                        printf '%s: service %s sets traefik.enable to %s, which is not a boolean Traefik accepts\n' \
                            "${file}" "${svc}" "${labels["${key}"]}"
                        ;;
                    esac
                fi
            fi
            [[ "${name}" == traefik.http.* ]] && http_any["${svc}"]=1
            [[ "${name}" =~ ^traefik\.(tcp|udp)\. ]] && l4_any["${svc}"]=1
        done

        # Traefik skips the default HTTP router of an enabled container only
        # when it has TCP or UDP configuration and no HTTP router, service or
        # middleware label. Otherwise, without an HTTP router label, it creates
        # one on every entrypoint.
        for svc in "${!enabled[@]}"; do
            for key in "${!routers[@]}"; do
                [[ "${key}" == "${svc}|"* ]] && continue 2
            done
            if [ -n "${http_any["${svc}"]:-}" ] || [ -z "${l4_any["${svc}"]:-}" ]; then
                printf '%s: service %s enables Traefik without an HTTP router, so its implicit router also attaches to monitoring\n' \
                    "${file}" "${svc}"
            fi
        done

        for key in "${!routers[@]}"; do
            svc="${key%%|*}"
            router="${key#*|}"
            attr="${svc}|traefik.http.routers.${router}"
            rule="${labels["${attr}.rule"]:-}"
            ep="${labels["${attr}.entrypoints"]:-}"
            ep="${ep//[[:space:]]/}"
            if [[ "${ep}" == *'$'* ]]; then
                printf '%s: router %s sets entrypoints through interpolation (%s); set them literally\n' "${file}" "${router}" "${ep}"
                continue
            fi
            if [ -z "${ep}" ]; then
                printf '%s: router %s has no entrypoints label, so it also attaches to monitoring\n' "${file}" "${router}"
                continue
            fi
            if [[ "${ep}" =~ (^,|,,|,$) ]]; then
                printf '%s: router %s has an empty item in its entrypoints (%s); list each entrypoint once\n' "${file}" "${router}" "${ep}"
                continue
            fi
            [[ ",${ep}," == *,monitoring,* ]] || continue
            problem="$(rule_problem "${router}" "${rule}")"
            if [ -z "${problem}" ]; then
                monitor_rules+=("${file}|${svc}|${router}|${rule}")
            else
                printf '%s: monitoring router %s %s: %s\n' "${file}" "${router}" "${problem}" "${rule}"
            fi
        done

        # A TCP router bypasses the HTTP health-path scoping entirely.
        for key in "${!tcp_routers[@]}"; do
            svc="${key%%|*}"
            router="${key#*|}"
            ep="${labels["${svc}|traefik.tcp.routers.${router}.entrypoints"]:-}"
            ep="${ep//[[:space:]]/}"
            if [[ "${ep}" == *'$'* ]]; then
                printf '%s: TCP router %s sets entrypoints through interpolation (%s); set them literally\n' "${file}" "${router}" "${ep}"
            elif [[ "${ep}" =~ (^,|,,|,$) ]]; then
                printf '%s: TCP router %s has an empty item in its entrypoints (%s); list each entrypoint once\n' "${file}" "${router}" "${ep}"
            elif [ -z "${ep}" ]; then
                printf '%s: TCP router %s has no entrypoints label, so it also attaches to monitoring\n' "${file}" "${router}"
            elif [[ ",${ep}," == *,monitoring,* ]]; then
                printf '%s: TCP router %s must not use the monitoring entrypoint\n' "${file}" "${router}"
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
                rule="${entry#"${file}|${svc}|"}"
                if rule_serves "${rule#*|}" "${host}" "${path}" "${method}"; then
                    used["${entry}"]=1
                    found=true
                    break
                fi
            done
            "${found}" || printf '%s: Gatus check %s %s (Host %s) on service %s has no monitoring router for that path and method\n' \
                "${file}" "${method}" "${url}" "${host}" "${svc}"
        done
    done

    # The file provider loads every file under the directory, recursively.
    local rules_file rules_files
    rules_files="$(find "${rules_dir}" -type f \( -name '*.yml' -o -name '*.yaml' -o -name '*.toml' \))" || return 1
    [ -z "${rules_files}" ] || rules_files="$(sort <<<"${rules_files}")"
    while IFS= read -r rules_file; do
        [ -n "${rules_file}" ] || continue
        if [[ "${rules_file}" == *.toml ]]; then
            printf '%s: TOML dynamic configuration is not checked by this guard; use YAML\n' "${rules_file}"
            continue
        fi
        out="$(file_routers "${rules_file}" http)" || return 1
        while IFS=$'\t' read -r name ep rule; do
            [ -n "${name}" ] || continue
            ep="${ep//[[:space:]]/}"
            if [ "${ep}" = - ]; then
                printf '%s: router %s has no entryPoints, so it also attaches to monitoring\n' "${rules_file}" "${name}"
            elif [[ "${ep}" =~ (^,|,,|,$) ]]; then
                printf '%s: router %s has an empty item in its entryPoints (%s)\n' "${rules_file}" "${name}" "${ep}"
            elif [[ ",${ep}," == *,monitoring,* ]]; then
                problem="$(rule_problem "${name}" "${rule}")"
                if [ -z "${problem}" ]; then
                    monitor_rules+=("${rules_file}|-|${name}|${rule}")
                else
                    printf '%s: monitoring router %s %s: %s\n' "${rules_file}" "${name}" "${problem}" "${rule}"
                fi
            fi
        done <<<"${out}"
        out="$(file_routers "${rules_file}" tcp)" || return 1
        while IFS=$'\t' read -r name ep rule; do
            [ -n "${name}" ] || continue
            ep="${ep//[[:space:]]/}"
            if [ "${ep}" = - ]; then
                printf '%s: TCP router %s has no entryPoints, so it also attaches to monitoring\n' "${rules_file}" "${name}"
            elif [[ "${ep}" =~ (^,|,,|,$) ]]; then
                printf '%s: TCP router %s has an empty item in its entryPoints (%s)\n' "${rules_file}" "${name}" "${ep}"
            elif [[ ",${ep}," == *,monitoring,* ]]; then
                printf '%s: TCP router %s must not use the monitoring entrypoint\n' "${rules_file}" "${name}"
            fi
        done <<<"${out}"
    done <<<"${rules_files}"

    # Static Gatus endpoints, for routers the label sidecar cannot express.
    out="$(yq -r '.endpoints[] | select(.url | test("^http://172\.30\.100\.6:8444")) |
        .url + "\t" + (.headers.Host // "") + "\t" + (.method // "GET")' "${gatus_config}")" || return 1
    while IFS=$'\t' read -r url host method; do
        [ -n "${url}" ] || continue
        path="$(gatus_path "${url}")"
        found=false
        # Mark every match: a server override repeats the base routers.
        for entry in "${monitor_rules[@]}"; do
            if rule_serves "${entry#*|*|*|}" "${host}" "${path}" "${method}"; then
                used["${entry}"]=1
                found=true
            fi
        done
        "${found}" || printf '%s: Gatus endpoint %s %s (Host %s) has no monitoring router for that path and method\n' \
            "${gatus_config}" "${method}" "${url}" "${host}"
    done <<<"${out}"

    # A scoped monitoring router that no Gatus check requests is an extra
    # unauthenticated route, not a health check.
    for entry in "${monitor_rules[@]}"; do
        router="${entry#*|*|}"
        router="${router%%|*}"
        [ -n "${used["${entry}"]:-}" ] && continue
        printf '%s: monitoring router %s serves no Gatus check through :8444\n' "${entry%%|*}" "${router}"
    done
}

# The sidecar decodes gatus.alerts with Go's json.Unmarshal into
# []map[string]any and drops the label on any error. Accept only what yields
# alerts: exactly one JSON value, a nonempty array of objects with a nonempty
# string type. yq's JSON decoder rejects malformed JSON, as Go does.
alerts_label_valid() {
    local out
    out="$(printf '%s' "$1" | yq ea -p json -o json -I0 '[.] | select(length == 1) | .[0] |
        select(type == "!!seq" and length > 0) |
        all_c(type == "!!map" and (.type | type) == "!!str" and .type != "")' 2>/dev/null)" || return 1
    [ "${out}" = true ]
}

# Prints "<STATUS><TAB><service directory>/<service>" for every service with an
# HTTP router rule in the base Compose files given: OK (a gatus.url on the
# monitoring entrypoint and a valid gatus.alerts), OPTOUT (gatus.enabled=false)
# or MISSING. Server overrides are skipped: the NAS Gatus sidecar only reads
# containers deployed from the base files.
gatus_coverage() {
    local file app svc label name value out
    local -A routed=() optout=() url=() alerts=()
    for file in "$@"; do
        [ -z "$(override_base "${file}")" ] || continue
        app="$(basename "$(dirname "${file}")")"
        out="$(compose_labels "${file}")" || return 1
        while IFS=$'\t' read -r svc label; do
            [ -n "${svc}" ] || continue
            svc="${app}/${svc}"
            if [ "${label}" = '!replace' ]; then
                unset 'routed[$svc]' 'optout[$svc]' 'url[$svc]' 'alerts[$svc]'
                continue
            fi
            # monitoring_violations already reports duplicate keys.
            [[ "${label}" == '!dup='* ]] && continue
            name="${label%%=*}"
            value="${label#*=}"
            if [[ "${name,,}" =~ ^traefik\.http\.routers\.[^.]+\.rule$ ]]; then
                routed["${svc}"]=1
            elif [ "${name}" = gatus.enabled ] && [ "${value}" = false ]; then
                optout["${svc}"]=1
            elif [ "${name}" = gatus.url ] && [[ "${value}" == "${GATUS_MONITOR_BASE}" ||
                "${value}" == "${GATUS_MONITOR_BASE}"[/?]* ]]; then
                url["${svc}"]=1
            elif [ "${name}" = gatus.alerts ]; then
                alerts_label_valid "${value}" && alerts["${svc}"]=1
            fi
        done <<<"${out}"
    done
    for svc in "${!routed[@]}"; do
        if [ -n "${optout["${svc}"]:-}" ]; then
            printf 'OPTOUT\t%s\n' "${svc}"
        elif [ -n "${url["${svc}"]:-}" ] && [ -n "${alerts["${svc}"]:-}" ]; then
            printf 'OK\t%s\n' "${svc}"
        else
            printf 'MISSING\t%s\n' "${svc}"
        fi
    done | sort
}

coverage_allowlisted() {
    local entry
    for entry in "${COVERAGE_ALLOWLIST[@]}"; do
        [ "${entry}" = "$1" ] && return 0
    done
    return 1
}

@test "monitoring routers serve only the Gatus health paths" {
    local files out
    out="$(compose_files "${REPO_ROOT}/services")"
    mapfile -t files <<<"${out}"
    [ "${#files[@]}" -gt 20 ]
    # yq warns about merge anchors on stderr; only stdout carries violations.
    run --separate-stderr monitoring_violations "${REPO_ROOT}/services/gatus/config/config.yaml" \
        "${REPO_ROOT}/services/traefik/config/rules" "${files[@]}"
    assert_success
    refute_output
}

@test "unscoped, unpinned and mismatched monitoring routers are flagged" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}/nested"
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
  mixedprotocol:
    labels:
      - "traefik.enable=true"
      - "traefik.tcp.routers.r-tcp.rule=HostSNI(`*`)"
      - "traefik.tcp.routers.r-tcp.entrypoints=postgres"
      - "traefik.http.services.ui.loadbalancer.server.port=8080"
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
  rootprefix:
    labels:
      - "traefik.http.routers.s-monitor.rule=Host(`s.example`) && PathPrefix(`/`) && Method(`GET`)"
      - "traefik.http.routers.s-monitor.entrypoints=monitoring"
  unapprovedprefix:
    labels:
      - "traefik.http.routers.t-monitor.rule=Host(`t.example`) && PathPrefix(`/health/`) && Method(`GET`)"
      - "traefik.http.routers.t-monitor.entrypoints=monitoring"
  spaced:
    labels:
      - "traefik.http.routers.u-rtr.rule=Host(`u.example`)"
      - "traefik.http.routers.u-rtr.entrypoints=https, monitoring"
      - "traefik.tcp.routers.v-tcp.rule=HostSNI(`*`)"
      - "traefik.tcp.routers.v-tcp.entrypoints=postgres, monitoring"
  extraroute:
    labels:
      - "traefik.http.routers.x-monitor.rule=Host(`x.example`) && Path(`/health`) && Method(`GET`)"
      - "traefik.http.routers.x-monitor.entrypoints=monitoring"
      - "traefik.http.routers.x-query.rule=Host(`x.example`) && Path(`/query/`) && Method(`GET`)"
      - "traefik.http.routers.x-query.entrypoints=monitoring"
      - "gatus.url=http://172.30.100.6:8444/health"
      - "gatus.headers.Host=x.example"
  interpolated:
    labels:
      - "traefik.http.routers.y-rtr.rule=Host(`y.example`)"
      - "traefik.http.routers.y-rtr.entrypoints=${MONITOR_ENTRYPOINT:-monitoring}"
      - "traefik.tcp.routers.z-tcp.rule=HostSNI(`*`)"
      - "traefik.tcp.routers.z-tcp.entrypoints=${TCP_ENTRYPOINT:-monitoring}"
  enableinterp:
    labels:
      - "traefik.enable=${TRAEFIK_ENABLE:-true}"
      - "traefik.http.services.q.loadbalancer.server.port=80"
  enableone:
    labels:
      - "traefik.enable=1"
      - "traefik.http.services.q1.loadbalancer.server.port=80"
  enableyes:
    labels:
      - "traefik.enable=yes"
  inheritfile:
    extends:
      file: ./shared.yaml
      service: labelled
  inheritlocal:
    extends: hostonly
  inheritplain:
    extends:
      file: ./shared.yaml
      service: plain
EOF
    cat >"${dir}/shared.yaml" <<'EOF'
---
services:
  labelled:
    labels:
      - "traefik.http.routers.w-monitor.rule=Host(`w.example`)"
      - "traefik.http.routers.w-monitor.entrypoints=monitoring"
  plain:
    image: example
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
    cat >"${rules}/nested/deep.yaml" <<'EOF'
---
http:
  routers:
    deep:
      entryPoints:
        - monitoring
      rule: "Host(`deep.example`)"
      service: deep
EOF
    printf '[http.routers.legacy]\n  rule = "Host(`legacy.example`)"\n' >"${rules}/legacy.toml"
    cat >"${BATS_TEST_TMPDIR}/gatus.yaml" <<'EOF'
---
endpoints:
  - name: unrouted
    url: "http://172.30.100.6:8444/portal/"
    headers:
      Host: "h.example"
EOF
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    assert_success
    assert_line --partial "monitoring router a-monitor rule must be"
    assert_line --partial "monitoring router b-monitor rule must be"
    assert_line --partial "monitoring router c-monitor rule must be"
    assert_line --partial "monitoring router d-monitor rule must be"
    assert_line --partial "router e-rtr has no entrypoints label"
    assert_line --partial "Gatus check GET http://172.30.100.6:8444/ (Host f.example)"
    assert_line --partial "Gatus check GET http://172.30.100.6:8444/health (Host i.example)"
    assert_line --partial "service implicit enables Traefik without an HTTP router"
    assert_line --partial "service mixedprotocol enables Traefik without an HTTP router"
    assert_line --partial "router k-rtr has no entrypoints label"
    assert_line --partial "monitoring router extra rule must be"
    assert_line --partial "TCP router n-tcp has no entrypoints label"
    assert_line --partial "TCP router o-tcp must not use the monitoring entrypoint"
    assert_line --partial "monitoring router s-monitor PathPrefix(\`/\`) matches every path"
    assert_line --partial "monitoring router t-monitor PathPrefix needs a reviewed PREFIX_ROUTERS entry"
    assert_line --partial "router open has no entryPoints"
    assert_line --partial "TCP router p-tcp has no entryPoints"
    assert_line --partial "TCP router q-tcp must not use the monitoring entrypoint"
    assert_line --partial "nested/deep.yaml: monitoring router deep rule must be"
    assert_line --partial "legacy.toml: TOML dynamic configuration is not checked"
    assert_line --partial "Gatus endpoint GET http://172.30.100.6:8444/portal/ (Host h.example)"
    assert_line --partial "monitoring router u-rtr rule must be"
    assert_line --partial "TCP router v-tcp must not use the monitoring entrypoint"
    assert_line --partial "service inheritfile inherits labels through extends (./shared.yaml)"
    assert_line --partial "service inheritlocal inherits labels through extends"
    refute_line --partial "service inheritplain"
    assert_line --partial "monitoring router x-query serves no Gatus check"
    refute_line --partial "monitoring router x-monitor serves no Gatus check"
    assert_line --partial "monitoring router f-monitor serves no Gatus check"
    assert_line --partial "monitoring router i-monitor serves no Gatus check"
    assert_line --partial "router y-rtr sets entrypoints through interpolation"
    assert_line --partial "TCP router z-tcp sets entrypoints through interpolation"
    assert_line --partial "service enableinterp sets traefik.enable through interpolation"
    assert_line --partial "service enableone enables Traefik without an HTTP router"
    assert_line --partial "service enableyes sets traefik.enable to yes"
    [ "${#lines[@]}" -eq 33 ]

    # A replacing override drops the base entrypoints label.
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.ext.yaml"
    assert_success
    assert_line --partial "compose.ext.yaml: router l-rtr has no entrypoints label"
}

@test "every deployed Compose filename is discovered and overrides merge over it" {
    local root="${BATS_TEST_TMPDIR}/services" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${root}/one" "${root}/two" "${root}/three/nested" "${root}/four/data" "${rules}"
    printf -- '---\nendpoints: []\n' >"${BATS_TEST_TMPDIR}/gatus.yaml"
    printf -- '---\nservices:\n  a:\n    labels:\n      - "traefik.http.routers.a-rtr.rule=Host(`a.example`)"\n' >"${root}/one/docker-compose.yml"
    printf -- '---\nservices:\n  b:\n    labels:\n      - "traefik.http.routers.b-rtr.rule=Host(`b.example`)"\n' >"${root}/two/docker-compose.yaml"
    printf -- '---\nservices:\n  c:\n    labels:\n      - "traefik.http.routers.c-rtr.rule=Host(`c.example`)"\n      - "traefik.http.routers.c-rtr.entrypoints=https"\n' >"${root}/three/nested/compose.yml"
    printf -- '---\nservices:\n  c:\n    labels: !override\n      - "traefik.http.routers.c-rtr.rule=Host(`c-ext.example`)"\n' >"${root}/three/nested/compose.ext.yaml"
    printf -- '---\nservices:\n  d:\n    labels:\n      - "traefik.http.routers.d-rtr.rule=Host(`d.example`)"\n' >"${root}/four/data/compose.yaml"

    mapfile -t files < <(compose_files "${root}")
    [ "${#files[@]}" -eq 4 ]
    run override_base "${root}/three/nested/compose.ext.yaml"
    assert_output "${root}/three/nested/compose.yml"
    run override_base "${root}/three/nested/compose.yml"
    refute_output

    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${files[@]}"
    assert_success
    assert_line --partial "one/docker-compose.yml: router a-rtr has no entrypoints label"
    assert_line --partial "two/docker-compose.yaml: router b-rtr has no entrypoints label"
    assert_line --partial "nested/compose.ext.yaml: router c-rtr has no entrypoints label"
    [ "${#lines[@]}" -eq 3 ]
}

@test "empty, keyless and multi-hop inherited labels fail closed" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}/c" "${rules}"
    printf -- '---\nendpoints: []\n' >"${BATS_TEST_TMPDIR}/gatus.yaml"
    cat >"${dir}/compose.yaml" <<'EOF'
---
services:
  emptyep:
    labels:
      - "traefik.http.routers.e1.rule=Host(`e1.example`)"
      - "traefik.http.routers.e1.entrypoints="
  blankep:
    labels:
      - "traefik.http.routers.e2.rule=Host(`e2.example`)"
      - "traefik.http.routers.e2.entrypoints=   "
  noequals:
    labels:
      - "traefik.http.routers.e3.rule=Host(`e3.example`)"
      - "traefik.http.routers.e3.entrypoints"
  nullmap:
    labels:
      traefik.http.routers.e4.rule: "Host(`e4.example`)"
      traefik.http.routers.e4.entrypoints:
  trailing:
    labels:
      - "traefik.http.routers.e5.rule=Host(`e5.example`)"
      - "traefik.http.routers.e5.entrypoints=https,"
  leading:
    labels:
      - "traefik.http.routers.e6.rule=Host(`e6.example`)"
      - "traefik.http.routers.e6.entrypoints=,internal"
  emptyhost:
    labels:
      - "traefik.http.routers.e7.rule=Host(``) && Path(`/health`) && Method(`GET`)"
      - "traefik.http.routers.e7.entrypoints=monitoring"
  emptyrule:
    labels:
      - "traefik.http.routers.e8.rule="
      - "traefik.http.routers.e8.entrypoints=monitoring"
  emptymw:
    labels:
      - "traefik.http.routers.e9.rule=Host(`e9.example`)"
      - "traefik.http.routers.e9.entrypoints=monitoring"
      - "traefik.http.routers.e9.middlewares="
  duplicate:
    labels:
      - "traefik.http.routers.e10.rule=Host(`e10.example`)"
      - "traefik.http.routers.e10.entrypoints=monitoring"
      - "traefik.http.routers.e10.entrypoints=https"
  hop:
    extends:
      file: ./b.yaml
      service: middle
  tcptrail:
    labels:
      - "traefik.enable=true"
      - "traefik.tcp.routers.e11.rule=HostSNI(`*`)"
      - "traefik.tcp.routers.e11.entrypoints=postgres,"
  samefile:
    extends:
      service: emptyhost
EOF
    cat >"${rules}/routers.yml" <<'EOF'
---
http:
  routers:
    e12:
      entryPoints:
        - https
        - ""
      rule: "Host(`e12.example`)"
      service: e12
EOF
    cat >"${dir}/b.yaml" <<'EOF'
---
services:
  middle:
    extends:
      file: ./c/c.yaml
      service: leaf
EOF
    cat >"${dir}/c/c.yaml" <<'EOF'
---
services:
  leaf:
    labels:
      - "traefik.http.routers.leaf-monitor.rule=Host(`leaf.example`)"
      - "traefik.http.routers.leaf-monitor.entrypoints=monitoring"
EOF
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    assert_success
    assert_line --partial "router e1 has no entrypoints label"
    assert_line --partial "router e2 has no entrypoints label"
    assert_line --partial "router e3 has no entrypoints label"
    assert_line --partial "router e4 has no entrypoints label"
    assert_line --partial "router e5 has an empty item in its entrypoints"
    assert_line --partial "router e6 has an empty item in its entrypoints"
    assert_line --partial "monitoring router e7 rule must be"
    assert_line --partial "monitoring router e8 rule must be"
    assert_line --partial "monitoring router e9 rule must be"
    assert_line --partial "label traefik.http.routers.e10.entrypoints is set more than once"
    assert_line --partial "service hop inherits labels through extends (./b.yaml -> ./c/c.yaml)"
    assert_line --partial "TCP router e11 has an empty item in its entrypoints"
    assert_line --partial "service samefile inherits labels through extends (service emptyhost)"
    assert_line --partial "router e12 has an empty item in its entryPoints"
    [ "${#lines[@]}" -eq 14 ]
}

@test "unresolvable extends chains fail closed" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}"
    printf -- '---\nendpoints: []\n' >"${BATS_TEST_TMPDIR}/gatus.yaml"
    cat >"${dir}/compose.yaml" <<'EOF'
---
services:
  loop1:
    extends: loop2
  loop2:
    extends: loop1
  missing:
    extends:
      file: ./b.yaml
      service: nowhere
EOF
    printf -- '---\nservices:\n  other:\n    image: example\n' >"${dir}/b.yaml"
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    assert_success
    assert_line --partial "service loop1 has an extends chain that cannot be resolved"
    assert_line --partial "service loop2 has an extends chain that cannot be resolved"
    assert_line --partial "service missing has an extends chain that cannot be resolved"

    printf -- '---\nservices:\n  a:\n    extends:\n      file: ./gone.yaml\n      service: x\n' >"${dir}/compose.yaml"
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    assert_failure
}

@test "a static Gatus endpoint covers a router repeated by an unchanged override" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}"
    cat >"${dir}/compose.yaml" <<'EOF'
---
services:
  guest:
    labels:
      - "traefik.http.routers.guest-monitor.rule=Host(`guest.example`) && Path(`/guest/`) && Method(`GET`)"
      - "traefik.http.routers.guest-monitor.entrypoints=monitoring"
EOF
    printf -- '---\nservices:\n  guest:\n    mem_limit: 512m\n' >"${dir}/compose.ext.yaml"
    cat >"${BATS_TEST_TMPDIR}/gatus.yaml" <<'EOF'
---
endpoints:
  - name: guest
    url: "http://172.30.100.6:8444/guest/"
    headers:
      Host: "guest.example"
EOF
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml" "${dir}/compose.ext.yaml"
    assert_success
    refute_output
}

@test "unreadable configuration fails instead of passing silently" {
    run compose_files "${BATS_TEST_TMPDIR}/missing"
    assert_failure
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${BATS_TEST_TMPDIR}/missing-rules"
    assert_failure
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}"
    printf -- '---\nendpoints: []\n' >"${BATS_TEST_TMPDIR}/gatus.yaml"
    printf -- '---\nservices:\n  app:\n    labels: [unclosed\n' >"${dir}/compose.yaml"
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    assert_failure

    printf -- '---\nservices: {}\n' >"${dir}/compose.yaml"
    printf -- '---\nendpoints: [unclosed\n' >"${BATS_TEST_TMPDIR}/gatus.yaml"
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml"
    assert_failure
}

@test "scoped monitoring routers and matching Gatus checks pass" {
    local dir="${BATS_TEST_TMPDIR}/app" rules="${BATS_TEST_TMPDIR}/rules"
    mkdir -p "${dir}" "${rules}/nested"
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
  nullextends:
    extends:
    labels:
      - "traefik.http.routers.ne.rule=Host(`ne.example`)"
      - "traefik.http.routers.ne.entrypoints=https"
  nullbase:
    extends: ~
    image: example
  nullchild:
    extends: nullbase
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
    cat >"${rules}/nested/routers.yml" <<'EOF'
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
tcp:
  routers:
    warehouse:
      entryPoints:
        - postgres
      rule: "HostSNI(`warehouse.example`)"
      service: warehouse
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
    PREFIX_ROUTERS=" portal "
    run monitoring_violations "${BATS_TEST_TMPDIR}/gatus.yaml" "${rules}" "${dir}/compose.yaml" "${dir}/compose.ext.yaml"
    assert_success
    refute_output
}

@test "routed services probe the monitoring entrypoint with alerts" {
    local out svc status
    local -a files=() offenders=()
    out="$(compose_files "${REPO_ROOT}/services")"
    mapfile -t files <<<"${out}"
    run --separate-stderr gatus_coverage "${files[@]}"
    assert_success
    [ "${#lines[@]}" -gt 20 ]
    while IFS=$'\t' read -r status svc; do
        [ "${status}" = MISSING ] || continue
        coverage_allowlisted "${svc}" || offenders+=("${svc}")
    done <<<"${output}"
    if ((${#offenders[@]} > 0)); then
        fail "$(printf 'Routed services without gatus.url=%s... and gatus.alerts (or gatus.enabled=false):' \
            "${GATUS_MONITOR_BASE}")$(printf '\n  %s' "${offenders[@]}")"
    fi
}

@test "coverage allowlist entries still need the exemption" {
    local out entry
    local -a files=()
    out="$(compose_files "${REPO_ROOT}/services")"
    mapfile -t files <<<"${out}"
    run --separate-stderr gatus_coverage "${files[@]}"
    assert_success
    for entry in "${COVERAGE_ALLOWLIST[@]}"; do
        grep -qxF "$(printf 'MISSING\t%s' "${entry}")" <<<"${output}" ||
            fail "Allowlisted ${entry} is compliant or gone; remove it from COVERAGE_ALLOWLIST"
    done
}

@test "coverage flags routed services without a monitored check and alerts" {
    local dir="${BATS_TEST_TMPDIR}/demo"
    mkdir -p "${dir}"
    cat >"${dir}/compose.yaml" <<'EOF'
---
services:
  web:
    labels:
      - "traefik.http.routers.web-rtr.rule=Host(`web.example`)"
  ok:
    labels:
      - "traefik.http.routers.ok-rtr.rule=Host(`ok.example`)"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - 'gatus.alerts=[{"type": "email"}]'
  map:
    labels:
      Traefik.HTTP.Routers.Map.Rule: "Host(`map.example`)"
      gatus.url: "http://172.30.100.6:8444"
      gatus.alerts: '[{"type": "email"}]'
  spoof:
    labels:
      - "traefik.http.routers.spoof-rtr.rule=Host(`spoof.example`)"
      - "gatus.url=http://172.30.100.6:84440/healthz"
      - 'gatus.alerts=[{"type": "email"}]'
  public:
    labels:
      - "traefik.http.routers.public-rtr.rule=Host(`public.example`)"
      - "gatus.url=https://public.example/"
      - 'gatus.alerts=[{"type": "email"}]'
  noalerts:
    labels:
      - "traefik.http.routers.noalerts-rtr.rule=Host(`noalerts.example`)"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - "gatus.alerts=[]"
  blankalerts:
    labels:
      - "traefik.http.routers.blankalerts-rtr.rule=Host(`blankalerts.example`)"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - "gatus.alerts=[ ]"
  badjson:
    labels:
      - "traefik.http.routers.badjson-rtr.rule=Host(`badjson.example`)"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - "gatus.alerts=[{type: email}]"
  twovalues:
    labels:
      - "traefik.http.routers.twovalues-rtr.rule=Host(`twovalues.example`)"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - 'gatus.alerts=[{"type": "email"}] [{"type": "custom"}]'
  notype:
    labels:
      - "traefik.http.routers.notype-rtr.rule=Host(`notype.example`)"
      - "gatus.url=http://172.30.100.6:8444/healthz"
      - "gatus.alerts=[{}]"
  off:
    labels:
      - "traefik.http.routers.off-rtr.rule=Host(`off.example`)"
      - "gatus.enabled=false"
  norouter:
    labels:
      - "gatus.alerts=[]"
EOF
    cat >"${dir}/compose.ext.yaml" <<'EOF'
---
services:
  extonly:
    labels:
      - "traefik.http.routers.extonly-rtr.rule=Host(`extonly.example`)"
EOF
    run --separate-stderr gatus_coverage "${dir}/compose.yaml" "${dir}/compose.ext.yaml"
    assert_success
    assert_output "$(printf '%s\n' \
        $'MISSING\tdemo/badjson' \
        $'MISSING\tdemo/blankalerts' \
        $'MISSING\tdemo/noalerts' \
        $'MISSING\tdemo/notype' \
        $'MISSING\tdemo/public' \
        $'MISSING\tdemo/spoof' \
        $'MISSING\tdemo/twovalues' \
        $'MISSING\tdemo/web' \
        $'OK\tdemo/map' \
        $'OK\tdemo/ok' \
        $'OPTOUT\tdemo/off')"
}
