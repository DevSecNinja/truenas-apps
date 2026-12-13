# Minimal Copilot CLI environment host for services/copilot-host.
#
# Runtime contents: glibc + C++ runtime, BusyBox (sh and core utilities),
# bash (the CLI runs agent shell commands with bash), git, the CA bundle and
# the Copilot CLI standalone binary (Node is bundled inside it, and so is
# ripgrep). No package manager, compiler, Node/npm or gh at runtime.

# Source of the CLI: the official, provenance-attested image. Its binary is
# byte-identical to the release asset copilot-linux-<arch>.tar.gz, and the
# CI workflow verifies this image's attestation before building.
FROM ghcr.io/github/copilot-cli:1.0.125@sha256:86952952c43e7971d3be7af9fae1356b50b6bb506b740af2737e53704274145f AS cli

# Build-only stage. apk and its keys never reach the runtime image.
FROM cgr.dev/chainguard/wolfi-base:latest@sha256:bfabb3bc945076de490603cd5bd0592c5cc1ae32b5f98450816754a08bd0ab3b AS rootfs

RUN set -eu; \
    apk add --no-cache --no-scripts --initdb --root /rootfs \
        --keys-dir /etc/apk/keys --repositories-file /etc/apk/repositories \
        wolfi-baselayout glibc ld-linux libgcc libstdc++ \
        ca-certificates-bundle busybox bash git; \
    rm -rf /rootfs/etc/apk/keys /rootfs/var/cache/apk; \
    for applet in $(/rootfs/bin/busybox --list); do \
        [ -e "/rootfs/bin/${applet}" ] || [ -e "/rootfs/usr/bin/${applet}" ] || [ -e "/rootfs/sbin/${applet}" ] \
            || [ -e "/rootfs/usr/sbin/${applet}" ] || ln -s busybox "/rootfs/bin/${applet}"; \
    done; \
    rm -f /rootfs/bin/su /rootfs/bin/login /rootfs/bin/passwd; \
    printf 'copilot:x:3135:3135:Copilot host:/home/copilot:/bin/bash\n' >> /rootfs/etc/passwd; \
    printf 'copilot:x:3135:\n' >> /rootfs/etc/group; \
    install -d -m 0700 -o 3135 -g 3135 /rootfs/home/copilot /rootfs/workspace; \
    install -d -m 1777 /rootfs/tmp

FROM scratch

# No version label: the cli stage's Renovate-managed FROM tag is the only
# source of the CLI version (`copilot --version` reports it at runtime).
LABEL org.opencontainers.image.source="https://github.com/DevSecNinja/truenas-apps" \
      org.opencontainers.image.title="Copilot CLI environment host" \
      org.opencontainers.image.description="Minimal non-root GitHub Copilot CLI host for truenas-apps copilot-host" \
      org.opencontainers.image.licenses="NOASSERTION"

COPY --from=rootfs /rootfs/ /
COPY --from=cli /usr/local/bin/copilot /usr/local/bin/copilot
COPY --from=cli /usr/share/licenses/copilot-cli/LICENSE.md /usr/share/licenses/copilot-cli/LICENSE.md

ENV HOME=/home/copilot \
    PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin \
    COPILOT_AUTO_UPDATE=false \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
USER 3135:3135
WORKDIR /workspace
# Same readiness rule as Compose: healthy only after the CLI printed the
# environment ID that GitHub returned on registration (see host.sh).
HEALTHCHECK --interval=5s --timeout=3s --start-period=60s --retries=5 \
    CMD ["grep", "-Eq", "^Environment ID: [^[:space:]]", "/tmp/copilot-host.startup"]
ENTRYPOINT ["/usr/local/bin/copilot"]
CMD ["--version"]
