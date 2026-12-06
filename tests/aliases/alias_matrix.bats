#!/usr/bin/env bats
# The same behavioural cases run against Bash, Zsh, and native Fish helpers.

load 'helpers/harness'
bats_require_minimum_version 1.5.0

setup() {
    harness_require_shells
    harness_setup
}

teardown() {
    harness_teardown
}

# The shared runner supplies one blank line by default. This variant leaves
# stdin closed so confirmation helpers exercise their actual EOF branch.
run_helper_eof() {
    local name="$1" command
    shift
    printf -v command '%q ' "${name}" "$@"
    case "${SHELL_UNDER_TEST}" in
    bash)
        run --separate-stderr env -u BASH_ENV -u ENV bash --noprofile --norc \
            -c 'shopt -s expand_aliases; source "$1" || exit; eval "$2"' \
            helper "${ALIASES_SH}" "${command}" </dev/null
        ;;
    zsh)
        run --separate-stderr zsh -f \
            -c 'source "$1" || exit; eval "$2"' \
            helper "${ALIASES_SH}" "${command}" </dev/null
        ;;
    fish)
        run --separate-stderr fish --no-config \
            -c 'source $argv[1]; or exit 99; set -l command (string join -- " " (string escape -- $argv[2..-1])); eval $command' \
            -- "${ALIASES_FISH}" "${name}" "$@" </dev/null
        ;;
    esac
}

# Define the three aliases used by older releases before sourcing. Fish has no
# legacy aliases to remove, so its parity case verifies safe re-sourcing.
run_after_legacy_aliases() {
    case "${SHELL_UNDER_TEST}" in
    bash)
        run --separate-stderr env -u BASH_ENV -u ENV bash --noprofile --norc -c '
            shopt -s expand_aliases
            alias dps="echo legacy-dps"
            alias dstats="echo legacy-dstats"
            alias dprune="echo legacy-dprune"
            source "$1" || exit
            source "$1" || exit
            dps
            dstats
            dprune
        ' helper "${ALIASES_SH}"
        ;;
    zsh)
        run --separate-stderr zsh -f -c '
            alias dps="echo legacy-dps"
            alias dstats="echo legacy-dstats"
            alias dprune="echo legacy-dprune"
            source "$1" || exit
            source "$1" || exit
            dps
            dstats
            dprune
        ' helper "${ALIASES_SH}"
        ;;
    fish)
        run --separate-stderr fish --no-config -c '
            source $argv[1]; or exit 99
            source $argv[1]; or exit 99
            dps
            dstats
            dprune
        ' -- "${ALIASES_FISH}"
        ;;
    esac
}

@test "aliases: Docker read-only helpers preserve public names and exact argv" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dps-bad
        assert_success
        run_helper dlog 'container with spaces'
        assert_success
        run_helper dre 'app with spaces'
        assert_success
        run_helper ddown 'app with spaces'
        assert_success
        run_helper dstats
        assert_success
        run_helper dprune
        assert_success
        run_helper dccd-logs
        assert_success
        assert_calls "$(call sudo docker ps -a --format 'table {{.Names}}\t{{.Status}}' --filter health=unhealthy --filter status=exited)
$(call sudo docker logs -f --tail 100 'container with spaces')
$(call sudo docker compose --project-name 'ix-app with spaces' restart)
$(call sudo docker compose --project-name 'ix-app with spaces' down)
$(call sudo docker stats --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}\t{{.PIDs}}')
$(call sudo docker image prune --all --force)
$(call sudo journalctl -t dccd -n 200 --no-pager)"
    done
}

@test "aliases: alias-compatible helpers forward extra arguments like the old aliases" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dps-bad --filter 'name=app with spaces'
        assert_success
        run_helper dstats --no-stream gatus
        assert_success
        run_helper dprune --filter until=24h
        assert_success
        run_helper dccd-logs -f --since '1 hour ago'
        assert_success
        assert_calls "$(call sudo docker ps -a --format 'table {{.Names}}\t{{.Status}}' --filter health=unhealthy --filter status=exited --filter 'name=app with spaces')
$(call sudo docker stats --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}\t{{.PIDs}}' --no-stream gatus)
$(call sudo docker image prune --all --force --filter until=24h)
$(call sudo journalctl -t dccd -n 200 --no-pager -f --since '1 hour ago')"
    done
}

@test "dps: prints the Docker header and sorts container rows" {
    stub_docker '*docker*ps*--format*) printf "table header\\nzeta\\nalpha\\n" ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dps
        assert_success
        assert_output $'table header\nalpha\nzeta'
        assert_calls "$(call sudo docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}')"
    done
}

@test "dccd deployment helpers: deploy, all, graceful, and decrypt with fixture paths" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper ddeploy 'one app'
        assert_success
        run_helper dccd-all
        assert_success
        run_helper dccd-graceful
        assert_success
        run_helper dccd-decrypt
        assert_success
        assert_calls "$(dccd_call -t -f -a 'one app')
$(dccd_call -t -B -f)
$(dccd_call -t -g)
$(call dccd.sh -d "${APPS}" -k "${APPS}/age.key" -D)"
    done
}

@test "dccd-all: backup freshness flag follows accepted values and rejects invalid input" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        for value in 1 true TRUE yes YES; do
            : >"${CALL_LOG}"
            DCCD_CHECK_BACKUPS="${value}" run_helper dccd-all
            assert_success
            assert_calls "$(dccd_call -t -B -f)"
        done
        for value in 0 false FALSE no NO; do
            : >"${CALL_LOG}"
            DCCD_CHECK_BACKUPS="${value}" run_helper dccd-all
            assert_success
            assert_calls "$(dccd_call -t -f)"
        done
        : >"${CALL_LOG}"
        DCCD_CHECK_BACKUPS='' run_helper dccd-all
        assert_success
        assert_calls "$(dccd_call -t -B -f)"
        : >"${CALL_LOG}"
        DCCD_CHECK_BACKUPS=invalid run_helper dccd-all
        assert_failure 2
        assert_stderr --partial "DCCD_CHECK_BACKUPS must be"
        assert_equal "" "$(cat "${CALL_LOG}")"
    done
}

@test "dccd-all: forwards server mode as distinct arguments" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        ALIASES_SERVER='unit server' run_helper dccd-all
        assert_success
        assert_calls "$(dccd_call -S 'unit server' -B -f)"
    done
}

@test "dccd-app: preserves positional order and splits mixed comma-separated apps" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dccd-app dozzle,drawio traefik,gatus
        assert_success
        assert_calls "$(dccd_call -t -f -a dozzle)
$(dccd_call -t -f -a drawio)
$(dccd_call -t -f -a traefik)
$(dccd_call -t -f -a gatus)"
    done
}

@test "dccd-app: deploys a single app and rejects missing or whitespace-only input" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dccd-app traefik
        assert_success
        assert_calls "$(dccd_call -t -f -a traefik)"

        : >"${CALL_LOG}"
        run_helper dccd-app
        assert_failure 1
        assert_stderr --partial "Usage: dccd-app"
        assert_equal "" "$(cat "${CALL_LOG}")"
        run_helper dccd-app $' \t\n\r '
        assert_failure 1
        assert_stderr --partial "Usage: dccd-app"
        assert_equal "" "$(cat "${CALL_LOG}")"
    done
}

@test "dccd-app: normalizes whitespace, ignores empty comma segments, and preserves glob literals" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dccd-app $' dozzle\tdrawio\ntraefik\rgatus ' ',,adguard,' 'scripts/dccd*'
        assert_success
        assert_calls "$(dccd_call -t -f -a dozzle)
$(dccd_call -t -f -a drawio)
$(dccd_call -t -f -a traefik)
$(dccd_call -t -f -a gatus)
$(dccd_call -t -f -a adguard)
$(dccd_call -t -f -a 'scripts/dccd*')"
    done
}

@test "dccd-app: rejects empty inputs and stops at the first deploy failure" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dccd-app ',,'
        assert_failure 1
        assert_stderr --partial "Usage: dccd-app"
        assert_equal "" "$(cat "${CALL_LOG}")"

        STUB_FAIL=broken run_helper dccd-app broken healthy
        assert_failure 23
        assert_stderr --partial "failed for 'broken' (exit 23)"
        assert_calls "$(dccd_call -t -f -a broken)"
    done
}

@test "dccd-app: forwards server mode and preserves whitespace within a server name" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        ALIASES_SERVER='unit server' run_helper dccd-app dozzle drawio
        assert_success
        assert_calls "$(dccd_call -S 'unit server' -f -a dozzle)
$(dccd_call -S 'unit server' -f -a drawio)"
    done
}

@test "dccd-down: accepts positional and comma-separated apps in server mode" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        ALIASES_SERVER='server with spaces' run_helper dccd-down alpha,beta gamma
        assert_success
        assert_calls "$(call dccd.sh -d "${APPS}" -S 'server with spaces' -R alpha)
$(call dccd.sh -d "${APPS}" -S 'server with spaces' -R beta)
$(call dccd.sh -d "${APPS}" -S 'server with spaces' -R gamma)"
    done
}

@test "dccd-down: --all removes every fixture service except shared" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dccd-down --all
        assert_success
        assert_calls "$(call dccd.sh -d "${APPS}" -t -R alpha)
$(call dccd.sh -d "${APPS}" -t -R beta)"
    done
}

@test "dccd-down: --all tolerates no service directories in shells with unmatched-glob errors" {
    rm -rf "${APPS}/services/"*
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dccd-down --all
        assert_success
        assert_equal "" "$(cat "${CALL_LOG}")"
    done
}

@test "dccd-down: rejects missing app input without calling dccd" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        run_helper dccd-down
        assert_failure 1
        assert_stderr --partial "Usage: dccd-down"
        assert_equal "" "$(cat "${CALL_LOG}")"
    done
}

@test "cleaning helpers: no-resource cases cover all individual clean aliases" {
    stub_docker '"docker ps -aq --filter status=exited --filter status=dead") ;;
    *"docker ps -aq --format"*) ;;
    *"docker images --filter dangling=true -q"*) ;;
    *"docker volume ls --filter dangling=true -q"*) ;;
    *"docker network ls --filter type=custom -q"*) ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dclean-stopped
        assert_success
        assert_output "No stopped containers found."
        run_helper dclean-orphans
        assert_success
        assert_output "No orphaned containers found."
        run_helper dclean-images
        assert_success
        assert_output "No dangling images found."
        run_helper dclean-volumes
        assert_success
        assert_output "No dangling volumes found."
        run_helper dclean-networks
        assert_success
        assert_output "No custom networks found."
        assert_calls "$(call sudo docker ps -aq --filter status=exited --filter status=dead)
$(call sudo docker ps -aq --format '{{.ID}}|{{.Names}}|{{index .Labels "com.docker.compose.project"}}')
$(call sudo docker images --filter dangling=true -q)
$(call sudo docker volume ls --filter dangling=true -q)
$(call sudo docker network ls --filter type=custom -q)"
    done
}

@test "dclean-stopped: confirms and removes only returned container ids" {
    stub_docker '"docker ps -aq --filter status=exited --filter status=dead") printf "id-1\\nid-2\\n" ;;
    *"docker ps -a --filter status=exited --filter status=dead"*) ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        HELPER_INPUT=y run_helper dclean-stopped
        assert_success
        assert_output --partial "Done."
        assert_calls "$(call sudo docker ps -aq --filter status=exited --filter status=dead)
$(call sudo docker ps -a --filter status=exited --filter status=dead --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}')
$(call sudo docker rm id-1 id-2)"
    done
}

@test "dclean-orphans: uses server projects without ix-prefix stripping" {
    stub_docker '"docker ps -aq --format"*) printf "id-1|old|server-old\\nid-2|current|beta\\nid-3|host|\\n" ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        ALIASES_SERVER=synthetic HELPER_INPUT=y run_helper dclean-orphans
        assert_success
        assert_output --partial "host (no compose project)"
        assert_output --partial "old (project: server-old, dir missing: services/server-old)"
        assert_calls "$(call sudo docker ps -aq --format '{{.ID}}|{{.Names}}|{{index .Labels "com.docker.compose.project"}}')
$(call sudo docker rm id-1 id-3)"
    done
}

@test "dclean-orphans: strips ix-prefix in TrueNAS mode and keeps fixture projects" {
    stub_docker '"docker ps -aq --format"*) printf "id-1|gone|ix-missing\\nid-2|kept|ix-beta\\n" ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        HELPER_INPUT=y run_helper dclean-orphans
        assert_success
        assert_output --partial "gone (project: ix-missing, dir missing: services/missing)"
        refute_output --partial "kept"
        assert_calls "$(call sudo docker ps -aq --format '{{.ID}}|{{.Names}}|{{index .Labels "com.docker.compose.project"}}')
$(call sudo docker rm id-1)"
    done
}

@test "dclean-images, dclean-volumes and dclean-networks: confirm their matching prune action" {
    stub_docker '*"-q"*) printf "resource-id\\n" ;;
    *"docker images --filter dangling=true --format"*) ;;
    *"docker volume ls --filter dangling=true"*) ;;
    *"docker network ls --filter type=custom"*) ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        HELPER_INPUT=y run_helper dclean-images
        assert_success
        assert_output --partial "Done."
        HELPER_INPUT=y run_helper dclean-volumes
        assert_success
        assert_output --partial "Done."
        HELPER_INPUT=y run_helper dclean-networks
        assert_success
        assert_output --partial "Done."
        assert_calls "$(call sudo docker images --filter dangling=true -q)
$(call sudo docker images --filter dangling=true --format 'table {{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.Size}}')
$(call sudo docker image prune --force)
$(call sudo docker volume ls --filter dangling=true -q)
$(call sudo docker volume ls --filter dangling=true)
$(call sudo docker volume prune --force)
$(call sudo docker network ls --filter type=custom -q)
$(call sudo docker network ls --filter type=custom)
$(call sudo docker network prune --force)"
    done
}

@test "dclean-all: runs the five cleanup sections without requiring Docker resources" {
    stub_docker '*" -q"*) ;;'
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper dclean-all
        assert_success
        assert_output --partial "=== Stopped containers ==="
        assert_output --partial "=== Orphaned containers ==="
        assert_output --partial "=== Dangling images ==="
        assert_output --partial "=== Dangling volumes ==="
        assert_output --partial "=== Unused networks ==="
        assert_output --partial "No custom networks found."
    done
}

@test "cleanup confirmations: n, blank input, and EOF never remove or prune" {
    stub_docker '"docker ps -aq --filter status=exited --filter status=dead") printf "stopped-id\\n" ;;
    *"docker ps -aq --format"*) printf "orphan-id|orphan|ix-missing\\n" ;;
    *"docker images --filter dangling=true -q"*) printf "image-id\\n" ;;
    *"docker volume ls --filter dangling=true -q"*) printf "volume-id\\n" ;;
    *"docker network ls --filter type=custom -q"*) printf "network-id\\n" ;;'

    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        for helper in dclean-stopped dclean-orphans dclean-images dclean-volumes dclean-networks; do
            : >"${CALL_LOG}"
            HELPER_INPUT=n run_helper "${helper}"
            assert_success
            assert_output --partial "Aborted."
            run cat "${CALL_LOG}"
            assert_success
            refute_output --partial "<rm>"
            refute_output --partial "prune"

            : >"${CALL_LOG}"
            HELPER_INPUT='' run_helper "${helper}"
            assert_success
            assert_output --partial "Aborted."
            run cat "${CALL_LOG}"
            assert_success
            refute_output --partial "<rm>"
            refute_output --partial "prune"

            : >"${CALL_LOG}"
            run_helper_eof "${helper}"
            assert_success
            assert_output --partial "Aborted."
            run cat "${CALL_LOG}"
            assert_success
            refute_output --partial "<rm>"
            refute_output --partial "prune"
        done
    done
}

@test "cleanup confirmations: uppercase Y invokes exactly the matching cleanup action" {
    stub_docker '"docker ps -aq --filter status=exited --filter status=dead") printf "stopped-id\\n" ;;
    *"docker ps -aq --format"*) printf "orphan-id|orphan|ix-missing\\n" ;;
    *"docker images --filter dangling=true -q"*) printf "image-id\\n" ;;
    *"docker volume ls --filter dangling=true -q"*) printf "volume-id\\n" ;;
    *"docker network ls --filter type=custom -q"*) printf "network-id\\n" ;;'

    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        for helper in dclean-stopped dclean-orphans dclean-images dclean-volumes dclean-networks; do
            : >"${CALL_LOG}"
            HELPER_INPUT=Y run_helper "${helper}"
            assert_success
            assert_output --partial "Done."
            case "${helper}" in
            dclean-stopped)
                expected="$(call sudo docker ps -aq --filter status=exited --filter status=dead)
$(call sudo docker ps -a --filter status=exited --filter status=dead --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}')
$(call sudo docker rm stopped-id)"
                ;;
            dclean-orphans)
                expected="$(call sudo docker ps -aq --format '{{.ID}}|{{.Names}}|{{index .Labels "com.docker.compose.project"}}')
$(call sudo docker rm orphan-id)"
                ;;
            dclean-images)
                expected="$(call sudo docker images --filter dangling=true -q)
$(call sudo docker images --filter dangling=true --format 'table {{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.Size}}')
$(call sudo docker image prune --force)"
                ;;
            dclean-volumes)
                expected="$(call sudo docker volume ls --filter dangling=true -q)
$(call sudo docker volume ls --filter dangling=true)
$(call sudo docker volume prune --force)"
                ;;
            dclean-networks)
                expected="$(call sudo docker network ls --filter type=custom -q)
$(call sudo docker network ls --filter type=custom)
$(call sudo docker network prune --force)"
                ;;
            esac
            assert_calls "${expected}"
        done
    done
}

@test "aliases: re-sourcing after legacy aliases preserves Docker helper execution" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_after_legacy_aliases
        assert_success
        refute_output --partial "legacy-"
        assert_calls "$(call sudo docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}')
$(call sudo docker stats --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}\t{{.PIDs}}')
$(call sudo docker image prune --all --force)"
    done
}

@test "sops-rekey: regenerates rules and updates fixture encrypted env files" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper sops-rekey "${APPS}"
        assert_success
        assert_output --partial "Done. Review changes with: git diff"
        assert_calls "$(call generate-sops-rules.sh -d "${APPS}")
$(call sops updatekeys -y "${APPS}/services/alpha/secret.sops.env")"
    done
}

@test "sops-rekey: stops after the first SOPS update failure" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        STUB_FAIL="${APPS}/services/alpha/secret.sops.env" run_helper sops-rekey "${APPS}"
        assert_failure 1
        assert_output --partial "FAILED: ${APPS}/services/alpha/secret.sops.env"
        assert_calls "$(call generate-sops-rules.sh -d "${APPS}")
$(call sops updatekeys -y "${APPS}/services/alpha/secret.sops.env")"
    done
}

@test "sops-rekey: does not update secrets if rule generation fails" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        STUB_FAIL=generate-sops-rules run_helper sops-rekey "${APPS}"
        assert_failure 1
        assert_calls "$(call generate-sops-rules.sh -d "${APPS}")"
    done
}

@test "sops-rekey: succeeds when no encrypted env files match the glob" {
    rm "${APPS}/services/alpha/secret.sops.env"
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper sops-rekey "${APPS}"
        assert_success
        assert_output --partial "Done. Review changes with: git diff"
        assert_calls "$(call generate-sops-rules.sh -d "${APPS}")"
    done
}

@test "destroy-app: rejects non-TrueNAS fixture paths without invoking destructive script" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        : >"${CALL_LOG}"
        run_helper destroy-app --dry-run alpha
        assert_failure 1
        assert_stderr --partial "only supported on TrueNAS"
        assert_equal "" "$(cat "${CALL_LOG}")"
    done
}

@test "halp: lists the shared public commands" {
    for SHELL_UNDER_TEST in "${ALIAS_SHELLS[@]}"; do
        run_helper halp
        assert_success
        assert_output --partial "dccd-app <apps>"
        assert_output --partial "dclean-all"
        assert_output --partial "sops-rekey [dir]"
        assert_output --partial "halp              Show this help message"
    done
}
