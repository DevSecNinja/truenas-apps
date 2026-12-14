#!/usr/bin/env python3
"""Reconcile Gitea pull mirrors with the repositories a GitHub account owns.

One-shot job (see services/gitea/README.md). It lists the owner's GitHub
repositories, creates missing Gitea pull mirrors, pauses mirrors whose
upstream disappeared, refreshes mirror credentials after a token change, and
fails when an active mirror is stale. Gitea's own cron performs the periodic
fetches; this job only manages the set of mirrors. Standard library only.

Secrets are never printed: errors report HTTP status codes and repository
names, not request bodies or URLs with credentials.
"""

from __future__ import annotations

import hashlib
import http.client
import json
import math
import os
import re
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timezone

SENTINELS = {"", "GENERATE", "CHANGE_ME", "CHANGEME", "TODO"}
ID_PREFIX = "github-id-"
RENAMED_PREFIX = "github-renamed-"
TOPIC_MISSING = "upstream-missing"
TOPIC_ARCHIVED = "upstream-archived"
TOPIC_EXCLUDED = "mirror-excluded"
TOPIC_RENAMED = "upstream-renamed"
STATUS_TOPICS = {TOPIC_MISSING, TOPIC_ARCHIVED, TOPIC_EXCLUDED, TOPIC_RENAMED}
REPO_NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,100}$")
DURATION_RE = re.compile(r"(\d+(?:\.\d+)?)(h|ms|us|µs|ns|m|s)")
DURATION_FACTORS = {"h": 3600, "m": 60, "s": 1, "ms": 1e-3, "us": 1e-6, "µs": 1e-6, "ns": 1e-9}


class SyncError(Exception):
    """A failure that must make the job exit non-zero."""


def log(level: str, msg: str, **fields: object) -> None:
    extra = "".join(f" {k}={json.dumps(v) if isinstance(v, str) else v}" for k, v in fields.items())
    print(f"level={level} msg={json.dumps(msg)}{extra}", flush=True)


def env_bool(name: str, default: bool) -> bool:
    value = os.environ.get(name, "").strip().lower()
    if not value:
        return default
    return value in {"1", "true", "yes", "on"}


def parse_duration(value: str) -> float:
    """Parse a Go duration such as 1h0m0s; 0 or 0s means paused."""
    value = (value or "").strip()
    if value in {"", "0"}:
        return 0.0
    total = 0.0
    pos = 0
    for match in DURATION_RE.finditer(value):
        if match.start() != pos:
            raise ValueError(f"invalid duration {value!r}")
        total += float(match.group(1)) * DURATION_FACTORS[match.group(2)]
        pos = match.end()
    if pos != len(value):
        raise ValueError(f"invalid duration {value!r}")
    return total


def parse_time(value: str | None) -> datetime | None:
    if not value:
        return None
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    # Gitea reports the zero time for mirrors that never synced.
    if parsed.year < 2000:
        return None
    return parsed


def normalize_clone_url(url: str) -> str:
    parts = urllib.parse.urlsplit(url or "")
    host = (parts.hostname or "").lower()
    if parts.port:
        host = f"{host}:{parts.port}"
    path = parts.path.rstrip("/")
    if path.endswith(".git"):
        path = path[:-4]
    return f"{parts.scheme.lower()}://{host}{path.lower()}"


def require_secret(name: str, value: str | None) -> str:
    value = (value or "").strip()
    if value.upper() in SENTINELS:
        raise SyncError(f"{name} is not configured")
    return value


@dataclass
class Config:
    github_token: str
    github_owner: str
    github_api: str
    github_clone_base: str
    gitea_url: str
    gitea_token: str
    org: str
    interval: str
    interval_seconds: float
    include_forks: bool
    include_archived: bool
    exclude: set[str]
    max_new: int
    stale_seconds: float
    state_dir: str
    wait_seconds: int
    force_credentials: bool
    allow_mass_pause: bool
    gatus_url: str
    gatus_token: str
    gatus_key: str
    migrate_timeout: int


def load_config() -> Config:
    env = os.environ
    token_file = env.get("GITEA_TOKEN_FILE", "/state/gitea-token")
    try:
        with open(token_file, encoding="utf-8") as handle:
            gitea_token = handle.read()
    except OSError as exc:
        raise SyncError(f"Gitea bot token file is unreadable ({exc.strerror})") from None
    try:
        interval = env.get("GITEA_MIRROR_INTERVAL", "1h")
        interval_seconds = parse_duration(interval)
        stale_grace = parse_duration(env.get("GITEA_MIRROR_STALE_GRACE", "1h"))
        stale_factor = float(env.get("GITEA_MIRROR_STALE_FACTOR", "3"))
        max_new = int(env.get("GITEA_MIRROR_MAX_NEW_PER_RUN", "10"))
        wait_seconds = int(env.get("GITEA_WAIT_SECONDS", "120"))
        migrate_timeout = int(env.get("GITEA_MIGRATE_TIMEOUT", "1800"))
    except ValueError as exc:
        raise SyncError(f"invalid setting: {exc}") from None
    if interval_seconds <= 0:
        raise SyncError("GITEA_MIRROR_INTERVAL must be positive")
    if not math.isfinite(stale_factor) or stale_factor <= 0 or not math.isfinite(stale_grace) or stale_grace < 0:
        raise SyncError("GITEA_MIRROR_STALE_FACTOR must be a positive number and GITEA_MIRROR_STALE_GRACE non-negative")
    owner = env.get("GITHUB_OWNER", "DevSecNinja").strip()
    return Config(
        github_token=require_secret("GITHUB_MIRROR_TOKEN", env.get("GITHUB_MIRROR_TOKEN")),
        github_owner=owner,
        github_api=env.get("GITHUB_API_URL", "https://api.github.com").rstrip("/"),
        github_clone_base=env.get("GITHUB_CLONE_BASE", "https://github.com").rstrip("/"),
        gitea_url=env.get("GITEA_URL", "http://gitea:3000").rstrip("/"),
        gitea_token=require_secret("Gitea bot token", gitea_token),
        org=env.get("GITEA_MIRROR_ORG", owner).strip() or owner,
        interval=interval,
        interval_seconds=interval_seconds,
        include_forks=env_bool("GITEA_MIRROR_INCLUDE_FORKS", True),
        include_archived=env_bool("GITEA_MIRROR_INCLUDE_ARCHIVED", True),
        exclude={x.strip().lower() for x in env.get("GITEA_MIRROR_EXCLUDE", "").split(",") if x.strip()},
        max_new=max_new,
        stale_seconds=stale_factor * interval_seconds + stale_grace,
        state_dir=env.get("STATE_DIR", "/state"),
        wait_seconds=wait_seconds,
        force_credentials=env_bool("GITEA_MIRROR_FORCE_CREDENTIAL_UPDATE", False),
        allow_mass_pause=env_bool("GITEA_MIRROR_ALLOW_MASS_PAUSE", False),
        gatus_url=env.get("GATUS_URL", "").rstrip("/"),
        gatus_token=env.get("GATUS_MIRROR_TOKEN", "").strip(),
        gatus_key=env.get("GATUS_ENDPOINT_KEY", "Webhooks_gitea-mirror-sync"),
        migrate_timeout=migrate_timeout,
    )


@dataclass
class Response:
    status: int
    headers: dict[str, str]
    body: object


class HttpStatusError(SyncError):
    def __init__(self, method: str, path: str, response: Response) -> None:
        self.response = response
        message = ""
        if isinstance(response.body, dict):
            message = " ".join(str(response.body.get("message", "")).split())[:200]
        super().__init__(f"{method} {path} returned HTTP {response.status} {message}".rstrip())


class Http:
    def __init__(self, base: str, auth: str, extra: dict[str, str] | None = None) -> None:
        self.base = base
        self.headers = {"Authorization": auth, "Accept": "application/json", "User-Agent": "gitea-mirror-sync"}
        self.headers.update(extra or {})

    def request(self, method: str, path: str, body: object = None, timeout: int = 60,
                ok: tuple[int, ...] = (200, 201, 204)) -> Response:
        url = path if path.startswith("http") else f"{self.base}{path}"
        shown = urllib.parse.urlsplit(url).path
        data = None
        headers = dict(self.headers)
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw, status = resp.read(), resp.status
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
        except urllib.error.HTTPError as exc:
            try:
                raw = exc.read()
            except (http.client.HTTPException, OSError):
                raw = b""
            status = exc.code
            resp_headers = {k.lower(): v for k, v in (exc.headers or {}).items()}
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError, OSError) as exc:
            raise SyncError(f"{method} {shown} failed: {getattr(exc, 'reason', exc)!s:.200}") from None
        try:
            parsed = json.loads(raw) if raw else None
        except ValueError:
            parsed = None
        response = Response(status, resp_headers, parsed)
        if status not in ok:
            raise HttpStatusError(method, shown, response)
        return response


@dataclass
class GitHubRepo:
    id: int
    name: str
    clone_url: str
    archived: bool
    fork: bool
    has_wiki: bool
    description: str


@dataclass
class GiteaRepo:
    name: str
    topics: list[str]
    mirror: bool
    interval: float
    updated: datetime | None
    created: datetime | None
    original_url: str
    # Gitea omits mirror_interval when a migration failed before it created the
    # mirror row; such a repository cannot be repaired in place.
    incomplete: bool = False
    private: bool = True

    def github_id(self) -> int | None:
        for topic in self.topics:
            suffix = topic[len(ID_PREFIX):]
            if topic.startswith(ID_PREFIX) and suffix.isdigit():
                return int(suffix)
        return None


def next_link(header: str) -> str | None:
    for part in header.split(","):
        section = part.split(";")
        if len(section) >= 2 and any(p.strip() == 'rel="next"' for p in section[1:]):
            return section[0].strip().strip("<>")
    return None


class GitHub:
    def __init__(self, cfg: Config) -> None:
        self.cfg = cfg
        self.http = Http(cfg.github_api, f"Bearer {cfg.github_token}", {
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        })

    def get(self, path: str) -> Response:
        try:
            return self.http.request("GET", path)
        except HttpStatusError as exc:
            status, headers = exc.response.status, exc.response.headers
            if status == 401:
                raise SyncError("GitHub authentication failed (HTTP 401); rotate GITHUB_MIRROR_TOKEN") from None
            if status in (403, 429) and (headers.get("x-ratelimit-remaining") == "0" or "retry-after" in headers):
                reset = headers.get("x-ratelimit-reset", "unknown")
                raise SyncError(f"GitHub rate limit reached (HTTP {status}, reset {reset})") from None
            raise

    def login(self) -> str:
        resp = self.get("/user")
        expiry = resp.headers.get("github-authentication-token-expiration", "")
        when = None
        for fmt in ("%Y-%m-%d %H:%M:%S %Z", "%Y-%m-%d %H:%M:%S %z"):
            try:
                when = datetime.strptime(expiry, fmt).replace(tzinfo=timezone.utc)
                break
            except ValueError:
                continue
        if when is not None:
            days = (when - datetime.now(timezone.utc)).days
            log("warn" if days < 30 else "info", "GitHub token expiry", days_left=days)
        if not isinstance(resp.body, dict) or not resp.body.get("login"):
            raise SyncError("GitHub /user response has no login")
        return str(resp.body["login"])

    def owned_repos(self) -> list[GitHubRepo]:
        repos: list[GitHubRepo] = []
        path: str | None = "/user/repos?affiliation=owner&visibility=all&per_page=100&sort=full_name"
        pages = 0
        while path:
            pages += 1
            if pages > 100:
                raise SyncError("GitHub pagination exceeded 100 pages")
            resp = self.get(path)
            if not isinstance(resp.body, list):
                raise SyncError("GitHub repository listing is not a list")
            for item in resp.body:
                owner = str((item.get("owner") or {}).get("login", ""))
                if owner.lower() != self.cfg.github_owner.lower():
                    continue
                repos.append(GitHubRepo(
                    id=int(item["id"]),
                    name=str(item["name"]),
                    clone_url=str(item.get("clone_url") or ""),
                    archived=bool(item.get("archived")),
                    fork=bool(item.get("fork")),
                    has_wiki=bool(item.get("has_wiki")),
                    description=str(item.get("description") or "")[:2048],
                ))
            path = next_link(resp.headers.get("link", ""))
        return repos


def quote(value: str) -> str:
    return urllib.parse.quote(value, safe="")


def to_gitea_repo(item: dict) -> GiteaRepo:
    try:
        interval = parse_duration(str(item.get("mirror_interval") or "0"))
    except ValueError:
        interval = 0.0
    return GiteaRepo(
        name=str(item.get("name", "")),
        topics=[str(t).lower() for t in (item.get("topics") or [])],
        mirror=bool(item.get("mirror")),
        interval=interval,
        updated=parse_time(item.get("mirror_last_sync_at")),
        created=parse_time(item.get("created_at")),
        original_url=str(item.get("original_url") or ""),
        incomplete=bool(item.get("mirror")) and bool(item.get("empty")) and not item.get("mirror_interval"),
        private=item.get("private") is not False,
    )


class Gitea:
    def __init__(self, cfg: Config) -> None:
        self.cfg = cfg
        self.http = Http(cfg.gitea_url, f"token {cfg.gitea_token}")
        self.repo_path = f"/api/v1/repos/{quote(cfg.org)}"

    def wait_ready(self) -> None:
        deadline = time.monotonic() + self.cfg.wait_seconds
        while True:
            try:
                self.http.request("GET", "/api/healthz", timeout=10)
                return
            except SyncError:
                if time.monotonic() >= deadline:
                    raise SyncError("Gitea did not become ready") from None
                time.sleep(3)

    def check_token(self) -> None:
        try:
            self.http.request("GET", "/api/v1/user")
        except HttpStatusError as exc:
            if exc.response.status in (401, 403):
                raise SyncError("Gitea bot token was rejected; delete data/mirror-sync/gitea-token and redeploy "
                                "(README: Reissue the bot token)") from None
            raise

    def ensure_org(self) -> None:
        try:
            self.http.request("GET", f"/api/v1/orgs/{quote(self.cfg.org)}")
            return
        except HttpStatusError as exc:
            if exc.response.status != 404:
                raise
        self.http.request("POST", "/api/v1/orgs", {"username": self.cfg.org, "visibility": "private"})
        log("info", "created Gitea organization", org=self.cfg.org)

    def list_repos(self) -> list[GiteaRepo]:
        repos: list[GiteaRepo] = []
        for page in range(1, 1001):
            resp = self.http.request("GET", f"/api/v1/orgs/{quote(self.cfg.org)}/repos?limit=50&page={page}")
            items = resp.body
            if not isinstance(items, list):
                raise SyncError("Gitea repository listing is not a JSON list")
            repos.extend(to_gitea_repo(item) for item in items)
            if len(items) < 50:
                return repos
        raise SyncError("Gitea pagination exceeded 1000 pages")

    def migrate(self, repo: GitHubRepo, login: str) -> None:
        self.http.request("POST", "/api/v1/repos/migrate", {
            "clone_addr": repo.clone_url,
            "repo_owner": self.cfg.org,
            "repo_name": repo.name,
            "auth_username": login,
            "auth_password": self.cfg.github_token,
            "mirror": True,
            "mirror_interval": self.cfg.interval,
            "private": True,
            "wiki": repo.has_wiki,
            "lfs": False,
            "description": repo.description,
            "issues": False,
            "pull_requests": False,
            "releases": False,
            "labels": False,
            "milestones": False,
        }, timeout=self.cfg.migrate_timeout, ok=(200, 201))

    def patch(self, name: str, body: dict) -> None:
        self.http.request("PATCH", f"{self.repo_path}/{quote(name)}", body)

    def set_topics(self, name: str, topics: list[str]) -> None:
        self.http.request("PUT", f"{self.repo_path}/{quote(name)}/topics", {"topics": sorted(set(topics))})


@dataclass
class Report:
    created: list[str] = field(default_factory=list)
    deferred: list[str] = field(default_factory=list)
    paused: list[str] = field(default_factory=list)
    resumed: list[str] = field(default_factory=list)
    renamed: list[str] = field(default_factory=list)
    stale: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)
    credentials_updated: int = 0


class Reconciler:
    def __init__(self, cfg: Config, github: GitHub, gitea: Gitea) -> None:
        self.cfg = cfg
        self.github = github
        self.gitea = gitea
        self.report = Report()
        self.attempts = 0
        # Name -> GitHub ID of mirrors whose recorded ID could not be written back.
        self.unresolved: dict[str, int] = {}
        # Name -> GitHub ID of migrations that may still be running.
        self.in_flight: dict[str, int] = {}

    @property
    def state_path(self) -> str:
        return os.path.join(self.cfg.state_dir, "state.json")

    def load_state(self) -> dict:
        try:
            with open(self.state_path, encoding="utf-8") as handle:
                data = json.load(handle)
        except (OSError, ValueError):
            return {}
        return data if isinstance(data, dict) else {}

    def save_state(self, data: dict) -> None:
        # A unique temporary file keeps a concurrent writer from renaming ours.
        fd, tmp = tempfile.mkstemp(dir=self.cfg.state_dir, prefix=".state-", suffix=".json")
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(data, handle)
        os.replace(tmp, self.state_path)

    def pending_ids(self) -> dict[str, int]:
        raw = self.load_state().get("pending_ids")
        if not isinstance(raw, dict):
            return {}
        return {str(k): v for k, v in raw.items() if isinstance(v, int) and not isinstance(v, bool)}

    def set_pending(self, name: str, gid: int | None) -> None:
        state = self.load_state()
        pending = state.get("pending_ids")
        pending = pending if isinstance(pending, dict) else {}
        if gid is None:
            pending.pop(name.lower(), None)
        else:
            pending[name.lower()] = gid
        if pending:
            state["pending_ids"] = pending
        else:
            state.pop("pending_ids", None)
        self.save_state(state)

    def recover_pending(self, local: list[GiteaRepo]) -> None:
        # A mirror whose ID topic write failed after migration is otherwise
        # untracked: a later upstream rename would leave it running, and a
        # repository reusing the name would find an unverifiable mirror.
        by_name = {r.name.lower(): r for r in local}
        for name, gid in self.pending_ids().items():
            repo = by_name.get(name)
            if repo is not None and repo.mirror and repo.incomplete:
                # The incomplete-migration handling applies; keep the record.
                self.in_flight[name] = gid
                continue
            if repo is None or not repo.mirror or repo.github_id() is not None or \
                    any(t.startswith(RENAMED_PREFIX) for t in repo.topics):
                self.set_pending(name, None)
                continue
            topics = sorted({t for t in repo.topics if not t.startswith(ID_PREFIX)} | {f"{ID_PREFIX}{gid}"})
            try:
                # Make it private first: an unresolved mirror is skipped by the
                # later privacy passes.
                self.ensure_private(repo)
                self.gitea.set_topics(repo.name, topics)
            except SyncError as exc:
                self.unresolved[name] = gid
                self.report.errors.append(f"{repo.name}: could not record its GitHub ID: {exc}")
                # Untracked, it would keep fetching by name; pause it until
                # its identity is recorded (update() resumes it).
                if repo.interval != 0:
                    try:
                        self.gitea.patch(repo.name, {"mirror_interval": "0s"})
                        repo.interval = 0
                        log("warn", "paused mirror until its GitHub ID is recorded", repo=repo.name)
                    except SyncError as pause_exc:
                        self.report.errors.append(f"{repo.name}: pause failed: {pause_exc}")
                continue
            repo.topics = topics
            self.set_pending(name, None)
            log("info", "recovered mirror identity", repo=repo.name)

    def in_scope(self, repo: GitHubRepo) -> bool:
        if repo.name.lower() in self.cfg.exclude:
            return False
        if repo.fork and not self.cfg.include_forks:
            return False
        return self.cfg.include_archived or not repo.archived

    def valid(self, repo: GitHubRepo) -> bool:
        parts = urllib.parse.urlsplit(repo.clone_url)
        base = urllib.parse.urlsplit(self.cfg.github_clone_base)
        expected = f"{base.path}/{self.cfg.github_owner}/{repo.name}".lower()
        if parts.scheme != base.scheme or parts.netloc.lower() != base.netloc.lower() or \
                parts.path.lower().removesuffix(".git") != expected or parts.query or parts.fragment:
            self.report.errors.append(f"{repo.name}: unexpected clone URL")
            return False
        if not REPO_NAME_RE.match(repo.name):
            self.report.errors.append(f"{repo.name}: unsupported repository name")
            return False
        return True

    def run(self) -> Report:
        login = self.github.login()
        if login.lower() != self.cfg.github_owner.lower():
            raise SyncError("GITHUB_MIRROR_TOKEN belongs to a different account than GITHUB_OWNER")
        upstream = self.github.owned_repos()
        self.gitea.wait_ready()
        self.gitea.check_token()
        self.gitea.ensure_org()
        local = self.gitea.list_repos()
        self.recover_pending(local)
        # Every managed mirror, active or frozen, must stay private on every
        # run, before any guard can stop it and independent of credential
        # rotation or any later change.
        for repo in local:
            if repo.mirror and (repo.github_id() is not None or any(t.startswith(RENAMED_PREFIX) for t in repo.topics)):
                try:
                    self.ensure_private(repo)
                except SyncError as exc:
                    self.report.errors.append(f"{repo.name}: could not make private: {exc}")
        # A mirror without a recorded ID (for example after lost job state)
        # cannot be matched to its repository and may fetch a reused name.
        for repo in local:
            if repo.mirror and not repo.incomplete and repo.github_id() is None and \
                    not any(t.startswith(RENAMED_PREFIX) for t in repo.topics) and \
                    repo.name.lower() not in self.unresolved:
                try:
                    self.ensure_private(repo)
                    if repo.interval != 0:
                        self.gitea.patch(repo.name, {"mirror_interval": "0s"})
                        repo.interval = 0
                    self.report.errors.append(f"{repo.name}: mirror without a recorded GitHub ID; paused until "
                                              "verified (see the Gitea README)")
                except SyncError as exc:
                    self.report.errors.append(f"{repo.name}: could not pause unidentified mirror: {exc}")
        excluded = {r.id for r in upstream if not self.in_scope(r)}
        listed = {r.id for r in upstream}
        wanted = {r.id: r for r in upstream if r.id not in excluded and self.valid(r)}
        by_name = {r.name.lower(): r for r in local}
        by_id: dict[int, GiteaRepo] = {}
        for repo in local:
            gid = repo.github_id()
            if gid is None or not repo.mirror:
                continue
            if gid in by_id:
                self.report.errors.append(f"{repo.name}: duplicate {ID_PREFIX}{gid} topic")
                continue
            by_id[gid] = repo

        self.guard_mass_pause(listed, excluded, by_id)
        self.rotate_credentials(login, local)

        for gid in sorted(by_id):
            if gid in excluded:
                self.pause(by_id[gid], TOPIC_EXCLUDED)
            elif gid not in listed:
                self.pause(by_id[gid], TOPIC_MISSING)

        for repo in sorted(wanted.values(), key=lambda r: r.name.lower()):
            try:
                self.reconcile(repo, by_id.get(repo.id), by_name, login)
            except SyncError as exc:
                self.report.errors.append(f"{repo.name}: {exc}")

        # Leftovers of repositories no longer wanted get no reconcile pass;
        # report overdue ones so a failed migration is never silent.
        wanted_names = {r.name.lower() for r in wanted.values()}
        now = datetime.now(timezone.utc)
        for repo in local:
            if repo.incomplete and repo.name.lower() not in wanted_names and (
                    repo.created is None or (now - repo.created).total_seconds() >= 2 * self.cfg.migrate_timeout):
                self.report.errors.append(f"{repo.name}: an incomplete migration is left behind; inspect it and "
                                          "delete it manually (see the Gitea README)")
        self.check_staleness(wanted)
        return self.report

    def guard_mass_pause(self, listed: set[int], excluded: set[int], by_id: dict[int, GiteaRepo]) -> None:
        active = [gid for gid, repo in by_id.items() if repo.interval > 0]
        vanished = [gid for gid in active if gid not in listed and gid not in excluded]
        if not active or not vanished or self.cfg.allow_mass_pause:
            return
        if not listed or (len(vanished) > 3 and len(vanished) * 2 > len(active)):
            raise SyncError(
                f"refusing to pause {len(vanished)} of {len(active)} active mirrors; check the token's "
                "repository access, or set GITEA_MIRROR_ALLOW_MASS_PAUSE=1 for one run")

    def rotate_credentials(self, login: str, local: list[GiteaRepo]) -> None:
        fingerprint = hashlib.sha256(f"{login}\0{self.cfg.github_token}".encode()).hexdigest()[:16]
        previous = self.load_state().get("token_fingerprint")
        # An unknown fingerprint (first run, lost or corrupt state) also refreshes,
        # so restored mirrors never stay on an older token.
        rotate = self.cfg.force_credentials or previous != fingerprint
        if rotate:
            managed = [r for r in local if r.mirror and not r.incomplete and (
                r.github_id() is not None or any(t.startswith(RENAMED_PREFIX) for t in r.topics))]
            failures = 0
            for repo in managed:
                try:
                    self.ensure_private(repo)
                    self.set_credentials(repo.name, login)
                    self.report.credentials_updated += 1
                except SyncError as exc:
                    failures += 1
                    self.report.errors.append(f"{repo.name}: credential update failed: {exc}")
            if failures:
                return
            if managed:
                log("info", "mirror credentials updated", mirrors=self.report.credentials_updated)
        # A pending migration may finish later with the old token; keep
        # rotating on later runs until every pending ID is resolved.
        if previous != fingerprint and not self.pending_ids():
            state = self.load_state()
            state["token_fingerprint"] = fingerprint
            self.save_state(state)

    def set_credentials(self, name: str, login: str) -> None:
        self.gitea.patch(name, {"mirror_username": login, "mirror_password": self.cfg.github_token})

    def pause(self, repo: GiteaRepo, reason: str) -> None:
        topics = set(repo.topics)
        try:
            self.ensure_private(repo)
            if repo.interval == 0 and reason in topics:
                return
            if repo.interval != 0:
                self.gitea.patch(repo.name, {"mirror_interval": "0s"})
            topics -= {TOPIC_MISSING, TOPIC_EXCLUDED}
            topics.add(reason)
            self.gitea.set_topics(repo.name, sorted(topics))
            self.report.paused.append(f"{repo.name} ({reason})")
            log("warn", "paused mirror; upstream not in scope", repo=repo.name, reason=reason)
        except SyncError as exc:
            self.report.errors.append(f"{repo.name}: pause failed: {exc}")

    def reconcile(self, gh: GitHubRepo, existing: GiteaRepo | None, by_name: dict[str, GiteaRepo],
                  login: str) -> None:
        if gh.name.lower() in self.unresolved or gh.id in self.unresolved.values():
            raise SyncError("an existing mirror's GitHub ID is not recorded yet; retrying next run")
        if any(gid == gh.id and name != gh.name.lower() for name, gid in self.in_flight.items()):
            # A second mirror now would share the GitHub ID once it finishes.
            raise SyncError("a migration of this repository under an earlier name is still pending; "
                            "retrying next run")
        if existing is not None and existing.name.lower() != gh.name.lower():
            # Check the new name before freezing the current copy, so a
            # collision keeps its ID for a later retry.
            target = by_name.get(gh.name.lower())
            revivable = target is not None and target.mirror and not target.incomplete and \
                f"{RENAMED_PREFIX}{gh.id}" in target.topics and \
                normalize_clone_url(target.original_url) == normalize_clone_url(gh.clone_url)
            if target is not None and not revivable:
                # Stop fetching the old URL, which GitHub redirects only until
                # the name is reused; the kept ID lets a later run retry.
                if existing.interval != 0:
                    self.gitea.patch(existing.name, {"mirror_interval": "0s"})
                raise SyncError("renamed upstream, but a different Gitea repository already uses the new name; "
                                "the old mirror is paused")
            self.retire_renamed(existing, gh)
            if revivable:
                # Renamed back: the frozen copy of this same repository resumes.
                self.revive(target, gh, login)
                return
            existing = None
        if existing is not None:
            self.update(existing, gh)
            return
        clash = by_name.get(gh.name.lower())
        if clash is not None and clash.mirror and not clash.incomplete and clash.github_id() is None and \
                f"{RENAMED_PREFIX}{gh.id}" in clash.topics and \
                normalize_clone_url(clash.original_url) == normalize_clone_url(gh.clone_url):
            # A frozen copy of this same repository, with no active copy left
            # (for example after a failed revival): resume it.
            self.revive(clash, gh, login)
            return
        if clash is not None:
            frozen = TOPIC_RENAMED in clash.topics or any(t.startswith(RENAMED_PREFIX) for t in clash.topics)
            same_upstream = clash.mirror and clash.github_id() is None and not frozen and \
                normalize_clone_url(clash.original_url) == normalize_clone_url(gh.clone_url)
            if same_upstream and clash.incomplete:
                age = (datetime.now(timezone.utc) - clash.created).total_seconds() if clash.created else None
                if age is not None and age < 2 * self.cfg.migrate_timeout:
                    # Gitea may still be cloning after the client request timed out.
                    log("warn", "migration may still be running; checking again next run", repo=clash.name)
                    self.report.deferred.append(gh.name)
                    return
                # A failed migration leaves a repository without a mirror row.
                # It may still hold cloned history, so never delete it
                # automatically: fail closed and leave cleanup to the operator.
                raise SyncError("an incomplete migration is left behind; inspect it and delete it manually "
                                "(see the Gitea README), then rerun")
            if same_upstream:
                # A mirror without a recorded ID cannot prove which repository
                # it belongs to: its URL and dates survive renames and name
                # reuse. Stop its fetches and leave its identity to the operator.
                self.ensure_private(clash)
                if clash.interval != 0:
                    self.gitea.patch(clash.name, {"mirror_interval": "0s"})
                raise SyncError("an unmanaged mirror already uses this name; it is paused until its GitHub ID is "
                                "verified and recorded (see the Gitea README)")
            raise SyncError("a different Gitea repository already uses this name")
        # Budget attempts, not successes: a failed migration can still leave a
        # repository behind, so failures must not bypass the cap.
        if self.attempts >= self.cfg.max_new:
            self.report.deferred.append(gh.name)
            return
        self.attempts += 1
        log("info", "creating mirror", repo=gh.name)
        # Record the immutable ID first, so a failed topic write below cannot
        # leave an untracked mirror (see recover_pending).
        self.set_pending(gh.name, gh.id)
        self.gitea.migrate(gh, login)
        # Count the mirror as soon as it exists.
        self.report.created.append(gh.name)
        self.gitea.set_topics(gh.name, self.desired_topics([], gh))
        self.set_pending(gh.name, None)

    def revive(self, repo: GiteaRepo, gh: GitHubRepo, login: str) -> None:
        self.ensure_private(repo)
        self.set_credentials(repo.name, login)
        self.report.credentials_updated += 1
        self.gitea.set_topics(repo.name, self.desired_topics(repo.topics, gh))
        self.gitea.patch(repo.name, {"mirror_interval": self.cfg.interval})
        self.report.resumed.append(repo.name)
        log("info", "upstream renamed back; resumed the earlier mirror", repo=repo.name)

    @staticmethod
    def desired_topics(current: list[str], gh: GitHubRepo) -> list[str]:
        topics = {t for t in current if t not in STATUS_TOPICS and not t.startswith((ID_PREFIX, RENAMED_PREFIX))}
        topics.add(f"{ID_PREFIX}{gh.id}")
        if gh.archived:
            topics.add(TOPIC_ARCHIVED)
        return sorted(topics)

    def ensure_private(self, repo: GiteaRepo) -> None:
        # FORCE_PRIVATE covers only new repositories, so an existing public
        # mirror must become private before it fetches anything new.
        if not repo.private:
            self.gitea.patch(repo.name, {"private": True})
            repo.private = True
            log("warn", "made mirror private", repo=repo.name)

    def retire_renamed(self, repo: GiteaRepo, gh: GitHubRepo) -> None:
        # The stored remote still names the old repository. GitHub redirects it
        # only until the old name is reused, so freeze the old copy and mirror
        # the new name separately instead of risking a pruning fetch.
        if repo.interval != 0:
            self.gitea.patch(repo.name, {"mirror_interval": "0s"})
        topics = {t for t in repo.topics if not t.startswith(ID_PREFIX)} - {TOPIC_MISSING, TOPIC_EXCLUDED}
        topics.update({TOPIC_RENAMED, f"{RENAMED_PREFIX}{gh.id}"})
        self.gitea.set_topics(repo.name, sorted(topics))
        self.report.renamed.append(f"{repo.name} -> {gh.name}")
        log("warn", "upstream renamed; froze the old mirror", old=repo.name, new=gh.name)

    def update(self, repo: GiteaRepo, gh: GitHubRepo) -> None:
        self.ensure_private(repo)
        topics = self.desired_topics(repo.topics, gh)
        if sorted(repo.topics) != topics:
            self.gitea.set_topics(repo.name, topics)
        if repo.interval != self.cfg.interval_seconds:
            self.gitea.patch(repo.name, {"mirror_interval": self.cfg.interval})
            if repo.interval == 0:
                self.report.resumed.append(repo.name)
                log("info", "resumed mirror", repo=repo.name)

    def check_staleness(self, wanted: dict[int, GitHubRepo]) -> None:
        now = datetime.now(timezone.utc)
        for repo in self.gitea.list_repos():
            gid = repo.github_id()
            if gid not in wanted or not repo.mirror or repo.interval <= 0:
                continue
            reference = repo.updated or repo.created
            if reference is None:
                continue
            age = (now - reference).total_seconds()
            if age > self.cfg.stale_seconds:
                self.report.stale.append(f"{repo.name} ({int(age // 3600)}h)")


def push_gatus(cfg: Config, success: bool, error: str, duration: float) -> None:
    if not cfg.gatus_url or not cfg.gatus_token:
        return
    query = urllib.parse.urlencode({"success": str(success).lower(), "error": error[:200],
                                    "duration": f"{int(duration)}s"})
    try:
        Http(cfg.gatus_url, f"Bearer {cfg.gatus_token}").request(
            "POST", f"/api/v1/endpoints/{quote(cfg.gatus_key)}/external?{query}", timeout=30)
    except SyncError as exc:
        log("warn", "Gatus status push failed", error=str(exc))


def main() -> int:
    started = time.monotonic()
    code = run(started)
    # `docker compose up --wait` treats a one-shot service that exits before its
    # first health check as failed, so only a fast success lingers briefly; a
    # failure exits at once so the deployment reports it.
    remaining = float(os.environ.get("MIN_RUNTIME_SECONDS", "0") or 0) - (time.monotonic() - started)
    if code == 0 and remaining > 0:
        time.sleep(remaining)
    return code


def acquire_lock(state_dir: str):
    """Serialize runs (deployment-started and manual) through a lock file."""
    import fcntl

    handle = open(os.path.join(state_dir, ".lock"), "a", encoding="utf-8")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        handle.close()
        return None
    return handle


def run(started: float) -> int:
    cfg: Config | None = None
    lock = None
    try:
        cfg = load_config()
        lock = acquire_lock(cfg.state_dir)
        if lock is None:
            log("warn", "another mirror sync run holds the lock; skipping this run")
            return 0
        report = Reconciler(cfg, GitHub(cfg), Gitea(cfg)).run()
    except SyncError as exc:
        log("error", "mirror sync failed", error=str(exc))
        if cfg is not None:
            push_gatus(cfg, False, str(exc), time.monotonic() - started)
        return 1
    finally:
        if lock is not None:
            lock.close()

    for name in report.stale:
        log("error", "stale mirror", repo=name)
    for problem in report.errors:
        log("error", "mirror problem", detail=problem)
    if report.deferred:
        log("warn", "new mirrors deferred to the next run", count=len(report.deferred))
    log("info", "mirror sync summary", created=len(report.created),
        deferred=len(report.deferred), paused=len(report.paused), resumed=len(report.resumed),
        renamed=len(report.renamed), stale=len(report.stale), errors=len(report.errors),
        credentials_updated=report.credentials_updated)
    failed = bool(report.stale or report.errors)
    summary = f"{len(report.errors)} error(s), {len(report.stale)} stale mirror(s)" if failed else ""
    push_gatus(cfg, not failed, summary, time.monotonic() - started)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
