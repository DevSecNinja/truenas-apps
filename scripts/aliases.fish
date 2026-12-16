# Fish helper functions for TrueNAS NAS administration.
# Native Fish versions of the helpers in aliases.sh (Bash and Zsh). Keep both
# files in step: tests/aliases/ runs the same behavioural tests against Bash,
# Zsh and Fish, and fails when an implementation drifts.
#
# Source this file from your Fish config with a one-time addition:
#   TrueNAS: echo 'source /mnt/vm-pool/apps/scripts/aliases.fish' >> ~/.config/fish/config.fish
#   Other:   echo 'source /opt/apps/scripts/aliases.fish' >> ~/.config/fish/config.fish
#
# dccd.sh updates this file on git pull. Re-source it or open a new shell to
# load updated functions into an already-running shell.
#
# APPS_DIR and the dccd mode are detected from /mnt/vm-pool/apps (TrueNAS, -t)
# or /opt/apps (-S <short hostname>). Set ALIASES_APPS_DIR (and ALIASES_SERVER
# for -S mode) before sourcing to use another checkout, as the tests do.
# DCCD_CHECK_BACKUPS works as a global or exported variable.

########################################
# Environment Detection
########################################

if test -n "$ALIASES_APPS_DIR"
    set -g APPS_DIR $ALIASES_APPS_DIR
    if test -n "$ALIASES_SERVER"
        set -g DCCD_MODE -S $ALIASES_SERVER
    else
        set -g DCCD_MODE -t
    end
else if test -d /mnt/vm-pool/apps
    set -g APPS_DIR /mnt/vm-pool/apps
    set -g DCCD_MODE -t
else if test -d /opt/apps
    set -g APPS_DIR /opt/apps
    set -g DCCD_MODE -S (hostname -s)
end

# Ask for confirmation on its own line of stdin; succeed only on y or Y.
function __aliases_confirm
    printf '%s' $argv[1]
    read -l -P '' reply
    switch "$reply"
        case y Y
            return 0
    end
    return 1
end

########################################
# Docker
########################################

# Show all containers with their health status
function dps
    sudo docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Image}}" | begin
        read -l header
        printf '%s\n' "$header"
        sort
    end
end

# Show only unhealthy or exited containers
function dps-bad
    sudo docker ps -a --format "table {{.Names}}\t{{.Status}}" --filter "health=unhealthy" --filter "status=exited" $argv
end

# Follow logs for a container: dlog <container-name>
function dlog
    sudo docker logs -f --tail 100 "$argv[1]"
end

# Restart a compose stack by app name: dre <appname>
function dre
    sudo docker compose --project-name "ix-$argv[1]" restart
end

# Pull and redeploy a single app via dccd: ddeploy <appname>
function ddeploy
    bash "$APPS_DIR/scripts/dccd.sh" \
        -d "$APPS_DIR" \
        -k "$APPS_DIR/age.key" \
        -x shared $DCCD_MODE -f -a "$argv[1]"
end

# Bring down a compose stack by app name: ddown <appname>
function ddown
    sudo docker compose --project-name "ix-$argv[1]" down
end

# Bring down one or more apps via dccd (server-aware with compose overrides).
# Accepts space-separated and/or comma-separated app names, or --all for every service.
function dccd-down
    if test -z "$APPS_DIR"
        echo "ERROR: APPS_DIR is not set." >&2
        return 1
    end

    if test (count $argv) -eq 0
        echo "Usage: dccd-down <app> [<app> ...] | --all" >&2
        return 1
    end

    set -l apps
    for arg in $argv
        if test "x$arg" = x--all
            for svc_dir in $APPS_DIR/services/*/
                set -l svc_name (string replace -r '^.*/([^/]+)/$' '$1' -- $svc_dir)
                test "$svc_name" = shared; and continue
                set -a apps $svc_name
            end
        else
            set -a apps (string split , -- $arg)
        end
    end

    for app in $apps
        test -n "$app"; or continue
        bash "$APPS_DIR/scripts/dccd.sh" \
            -d "$APPS_DIR" \
            $DCCD_MODE -R "$app"
    end
end

# Show resource usage of all containers
function dstats
    sudo docker stats --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}\t{{.PIDs}}" $argv
end

# Prune unused images
function dprune
    sudo docker image prune --all --force $argv
end

########################################
# Cleaning (confirmation-gated)
########################################

# Remove all stopped/exited/dead containers (with confirmation)
function dclean-stopped
    set -l ids (sudo docker ps -aq --filter status=exited --filter status=dead | string match -v '')
    if test (count $ids) -eq 0
        echo "No stopped containers found."
        return 0
    end
    echo "Stopped containers to remove:"
    sudo docker ps -a --filter status=exited --filter status=dead \
        --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
    if __aliases_confirm "Remove all of the above? [y/N] "
        sudo docker rm $ids
        echo "Done."
    else
        echo "Aborted."
    end
end

# Remove orphaned containers — those whose Compose project has no matching
# services/<app>/ directory, and those started outside of Compose entirely.
function dclean-orphans
    if test -z "$APPS_DIR"
        echo "ERROR: APPS_DIR is not set — cannot determine which projects are active."
        return 1
    end

    set -l orphan_ids
    set -l orphan_names

    for line in (sudo docker ps -aq --format '{{.ID}}|{{.Names}}|{{index .Labels "com.docker.compose.project"}}')
        # Pad so missing fields read as empty, like Bash read.
        set -l fields (string split -m 2 '|' -- $line) '' '' ''
        set -l cid $fields[1]
        set -l cname $fields[2]
        set -l project $fields[3]
        test -n "$cid"; or continue

        # No compose project label → started outside Compose
        if test -z "$project"
            set -a orphan_ids $cid
            set -a orphan_names "$cname (no compose project)"
            continue
        end

        # In TrueNAS mode strip the ix- prefix to get the service directory name
        set -l app_name $project
        if test "x$DCCD_MODE" = x-t
            set app_name (string replace -r '^ix-' '' -- $project)
        end

        # Flag the container if its services directory no longer exists
        if not test -d "$APPS_DIR/services/$app_name"
            set -a orphan_ids $cid
            set -a orphan_names "$cname (project: $project, dir missing: services/$app_name)"
        end
    end

    if test (count $orphan_ids) -eq 0
        echo "No orphaned containers found."
        return 0
    end

    echo "Orphaned containers to remove:"
    printf '  %s\n' $orphan_names
    if __aliases_confirm "Remove all of the above? [y/N] "
        sudo docker rm $orphan_ids
        echo "Done."
    else
        echo "Aborted."
    end
end

# Remove dangling (unreferenced) images (with confirmation)
function dclean-images
    set -l count (sudo docker images --filter dangling=true -q | count)
    if test "$count" -eq 0
        echo "No dangling images found."
        return 0
    end
    echo "Dangling images to remove ($count):"
    sudo docker images --filter dangling=true --format "table {{.Repository}}\t{{.Tag}}\t{{.ID}}\t{{.Size}}"
    if __aliases_confirm "Remove all of the above? [y/N] "
        sudo docker image prune --force
        echo "Done."
    else
        echo "Aborted."
    end
end

# Remove unused (dangling) volumes (with confirmation)
function dclean-volumes
    set -l count (sudo docker volume ls --filter dangling=true -q | count)
    if test "$count" -eq 0
        echo "No dangling volumes found."
        return 0
    end
    echo "Dangling volumes to remove ($count):"
    sudo docker volume ls --filter dangling=true
    if __aliases_confirm "Remove all of the above? [y/N] "
        sudo docker volume prune --force
        echo "Done."
    else
        echo "Aborted."
    end
end

# Remove unused custom networks (with confirmation)
function dclean-networks
    set -l count (sudo docker network ls --filter type=custom -q | count)
    if test "$count" -eq 0
        echo "No custom networks found."
        return 0
    end
    echo "Custom networks (Docker will only remove those with no active endpoints):"
    sudo docker network ls --filter type=custom
    if __aliases_confirm "Prune unused networks? [y/N] "
        sudo docker network prune --force
        echo "Done."
    else
        echo "Aborted."
    end
end

# Run all cleaning steps in sequence
function dclean-all
    echo "=== Stopped containers ==="
    dclean-stopped
    echo ""
    echo "=== Orphaned containers ==="
    dclean-orphans
    echo ""
    echo "=== Dangling images ==="
    dclean-images
    echo ""
    echo "=== Dangling volumes ==="
    dclean-volumes
    echo ""
    echo "=== Unused networks ==="
    dclean-networks
end

########################################
# DCCD (Docker Compose Continuous Deploy)
########################################

# Force-deploy all apps, excluding shared, then verify database backups.
# Set DCCD_CHECK_BACKUPS=0 to skip the backup freshness check.
function dccd-all
    set -l backup_check_args
    set -l check_backups "$DCCD_CHECK_BACKUPS"
    test -n "$check_backups"; or set check_backups 1
    switch "$check_backups"
        case 1 true TRUE yes YES
            set backup_check_args -B
        case 0 false FALSE no NO
        case '*'
            echo "ERROR: DCCD_CHECK_BACKUPS must be 1/0, true/false, or yes/no." >&2
            return 2
    end

    bash "$APPS_DIR/scripts/dccd.sh" \
        -d "$APPS_DIR" \
        -k "$APPS_DIR/age.key" \
        -x shared $DCCD_MODE $backup_check_args -f
end

# Graceful deploy: only restart containers that changed
function dccd-graceful
    bash "$APPS_DIR/scripts/dccd.sh" \
        -d "$APPS_DIR" \
        -k "$APPS_DIR/age.key" \
        -x shared $DCCD_MODE -g
end

# Force-deploy one or more apps: dccd-app <app1> <app2> ... or dccd-app app1,app2,...
# Apps deploy in argument order; stop on the first failure and return its status.
function dccd-app
    if test -z "$APPS_DIR"
        echo "ERROR: APPS_DIR is not set." >&2
        return 1
    end

    set -l apps
    for arg in $argv
        for app in (string replace -ra '[[:space:]]' , -- $arg | string split ,)
            test -n "$app"; and set -a apps $app
        end
    end

    if test (count $apps) -eq 0
        echo "Usage: dccd-app <app1> [app2 ...] or dccd-app app1,app2,..." >&2
        return 1
    end

    for app in $apps
        bash "$APPS_DIR/scripts/dccd.sh" \
            -d "$APPS_DIR" \
            -k "$APPS_DIR/age.key" \
            -x shared $DCCD_MODE -f -a "$app"
        set -l rc $status
        if test $rc -ne 0
            echo "ERROR: dccd-app failed for '$app' (exit $rc)." >&2
            return $rc
        end
    end
end

# Decrypt all SOPS-encrypted env files without deploying
function dccd-decrypt
    bash "$APPS_DIR/scripts/dccd.sh" \
        -d "$APPS_DIR" \
        -k "$APPS_DIR/age.key" -D
end

# Destroy an app and its data (TrueNAS only). Lists every item and asks per item.
function destroy-app
    if test "$APPS_DIR" != /mnt/vm-pool/apps
        echo "ERROR: destroy-app is only supported on TrueNAS (APPS_DIR=/mnt/vm-pool/apps)." >&2
        return 1
    end
    bash "$APPS_DIR/scripts/truenas-destroy-app.sh" $argv
end

# View recent dccd cron job logs from the system journal (syslog tag set by logger -t dccd)
function dccd-logs
    sudo journalctl -t dccd -n 200 --no-pager $argv
end

########################################
# SOPS
########################################

# Regenerate .sops.yaml from servers.yaml and re-encrypt all secrets
# Run this after changing server-app mappings or Age keys
function sops-rekey
    set -l base_dir "$argv[1]"
    test -n "$base_dir"; or set base_dir (pwd)
    bash "$base_dir/scripts/generate-sops-rules.sh" -d "$base_dir"; or return 1
    echo ""
    echo "Re-encrypting all secret.sops.env files..."
    for f in $base_dir/services/*/secret.sops.env
        test -f "$f"; or continue
        echo "  $f"
        if not sops updatekeys -y "$f"
            echo "FAILED: $f"
            return 1
        end
    end
    echo "Done. Review changes with: git diff"
end

########################################
# Help
########################################

# Show all available aliases and functions
function halp
    printf '%s\n' \
        'Docker:' \
        '  dps               Show all containers (name, status, image)' \
        '  dps-bad           Show only unhealthy or exited containers' \
        '  dlog <name>       Follow logs for a container' \
        '  dre  <app>        Restart a compose stack by app name' \
        '  ddown <app>       Bring down a compose stack by app name' \
        '  dccd-down <app>   Bring down via dccd (server-aware, applies overrides)' \
        '  ddeploy <app>     Force-redeploy a single app via dccd' \
        '  dstats            Show resource usage of all containers' \
        '  dprune            Prune all unused images' \
        '' \
        'DCCD:' \
        '  dccd-all          Force-deploy all apps' \
        '  dccd-graceful     Graceful deploy (only restart changed)' \
        '  dccd-app <apps>   Force-deploy one or more apps (space or comma separated)' \
        '  dccd-decrypt      Decrypt all SOPS env files (no deploy)' \
        '  dccd-logs         View recent dccd cron job logs' \
        '' \
        'Destroy (TrueNAS, per-item confirmation):' \
        "  destroy-app [--dry-run] [--purge] <app>   Wipe an app's data; --purge also removes dataset/account" \
        '' \
        'SOPS:' \
        '  sops-rekey [dir]  Regenerate .sops.yaml and re-encrypt all secrets' \
        '' \
        'Cleaning (confirmation-gated):' \
        '  dclean-stopped    Remove all stopped/exited containers' \
        '  dclean-orphans    Remove containers with no matching services/ directory' \
        '  dclean-images     Remove dangling (unreferenced) images' \
        '  dclean-volumes    Remove dangling (unreferenced) volumes' \
        '  dclean-networks   Remove unused custom networks' \
        '  dclean-all        Run all cleaning steps in sequence' \
        '' \
        'Help:' \
        '  halp              Show this help message'
end
