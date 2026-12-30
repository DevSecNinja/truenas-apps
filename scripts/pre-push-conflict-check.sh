#!/usr/bin/env bash
#
# Pre-push hook: blocks a push when a pushed branch conflicts with its PR's
# base, before the push starts a CI run. Synced by config-sync from
# DevSecNinja/.github; the convention is documented in
# config-sync/templates/README.md#pre-push-conflict-check there.
#
# lefthook runs it with `use_stdin = true`:
#   run = "bash scripts/pre-push-conflict-check.sh {1} {2}"
# Args: the remote name and URL, as Git passes them to pre-push.
# Stdin: one `<local ref> <local sha> <remote ref> <remote sha>` line per ref.
# Exit 1 only for a merge conflict. Any other failure warns and exits 0,
# because CI is still the gate.

set -uo pipefail

remote="${1:-origin}"
remote_url="${2:-}"
[ -n "${remote_url}" ] || remote_url="$(git remote get-url "${remote}" 2>/dev/null || echo "${remote}")"
base_ref="refs/pre-push/base-$$"
# No credential prompt can hang the push.
export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1

trap 'git update-ref -d "${base_ref}" >/dev/null 2>&1 || true' EXIT

warn() {
    echo "pre-push-conflict-check: warning: $*; skipping the conflict check." >&2
}

# owner/repo of a GitHub URL or a local path, lowercased, to tell whether the
# PR's base repository is the remote being pushed to.
slug() {
    local s="${1%/}" repo rest
    s="${s%.git}"
    repo="${s##*[/:]}"
    rest="${s%[/:]*}"
    printf '%s/%s\n' "${rest##*[/:]}" "${repo}" | tr '[:upper:]' '[:lower:]'
}

default_branch() {
    local head
    head="$(git ls-remote --symref "${remote}" HEAD 2>/dev/null | sed -n 's|^ref: refs/heads/\(.*\)[[:space:]]HEAD$|\1|p')"
    [ -n "${head}" ] || head="$(git symbolic-ref --quiet --short "refs/remotes/${remote}/HEAD" 2>/dev/null)"
    printf '%s\n' "${head#"${remote}/"}"
}

# Returns 1 only when the branch conflicts with its base.
check_branch() {
    local branch="$1" sha="$2" source="${3#refs/heads/}" base="" base_repo="${remote}" pr url output status base_slug remote_slug

    if command -v gh >/dev/null 2>&1 &&
        pr="$(gh pr view "${branch}" --json baseRefName,url,state \
            --jq 'select(.state == "OPEN") | .baseRefName + " " + .url' 2>/dev/null)" &&
        [ -n "${pr}" ]; then
        base="${pr%% *}"
        url="${pr#* }"
        url="${url%/pull/*}"
        # A fork PR's base lives upstream, not in the fork being pushed to.
        base_slug="$(slug "${url}")"
        remote_slug="$(slug "${remote_url}")"
        if [ "${base_slug}" != "${remote_slug}" ]; then
            base_repo="${url}"
        fi
    fi
    if [ -z "${base}" ]; then
        base="$(default_branch)"
        if [ -z "${base}" ]; then
            warn "can't find the default branch of ${remote}"
            return 0
        fi
    fi
    # Pushing the base itself to its own repository: nothing to merge it into.
    # A fork's same-named branch (main into upstream main) is still checked.
    if [ "${branch}" = "${base}" ] && [ "${base_repo}" = "${remote}" ]; then
        return 0
    fi

    if ! git fetch --quiet --no-tags "${base_repo}" "+refs/heads/${base}:${base_ref}" >/dev/null 2>&1; then
        warn "can't fetch ${base} from ${base_repo}"
        return 0
    fi
    # merge-tree also exits 1 for a ref it can't resolve.
    if ! git rev-parse --verify --quiet "${base_ref}^{commit}" >/dev/null ||
        ! git rev-parse --verify --quiet "${sha}^{commit}" >/dev/null; then
        warn "can't resolve ${base} or ${sha}"
        return 0
    fi

    output="$(git merge-tree --write-tree --name-only "${base_ref}" "${sha}" 2>&1)"
    status=$?
    case "${status}" in
    0) return 0 ;;
    1)
        {
            echo "pre-push-conflict-check: ${branch} conflicts with ${base} (${base_repo}) in:"
            # The tree id comes first, then the conflicting files up to a blank line.
            printf '%s\n' "${output}" | sed -n '2,/^$/{/^$/!s/^/  /p;}'
            echo "Merge ${base} into ${branch} and resolve the conflicts before pushing."
            echo "With ${source} checked out (git switch ${source}), run:"
            echo "  git fetch ${base_repo} ${base} && git merge FETCH_HEAD"
        } >&2
        return 1
        ;;
    *)
        warn "git merge-tree failed with exit status ${status} (Git 2.38 or later is needed)"
        return 0
        ;;
    esac
}

result=0
while read -r local_ref local_sha remote_ref _; do
    [ -n "${local_ref}" ] || continue
    case "${remote_ref}" in
    refs/heads/*) ;;
    *) continue ;; # tags and other refs
    esac
    case "${local_sha}" in
    *[!0]*) ;;
    *) continue ;; # deletion
    esac
    # shellcheck disable=SC2310 # check_branch's status is the answer.
    check_branch "${remote_ref#refs/heads/}" "${local_sha}" "${local_ref}" || result=1
done

exit "${result}"
