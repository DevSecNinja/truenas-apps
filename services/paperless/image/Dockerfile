FROM ghcr.io/paperless-ngx/paperless-ngx:3.6.0@sha256:1b19c2776eac9188d3ce2dde9795ef97260c190ba8ad5abf77a3f8a74e2125d0

LABEL org.opencontainers.image.source="https://github.com/DevSecNinja/truenas-apps" \
      org.opencontainers.image.title="Paperless-ngx with Dutch OCR" \
      org.opencontainers.image.description="Upstream Paperless-ngx plus the Debian Tesseract Dutch language data"

# Upstream bundles eng, deu, fra, ita and spa. PAPERLESS_OCR_LANGUAGES would
# install nld with apt-get at every start, which needs root, a writable root
# filesystem and Debian mirror egress. Bake the language data in instead so
# the container runs rootless, read-only and offline.
RUN apt-get update \
    && apt-get install --yes --no-install-recommends tesseract-ocr-nld \
    && rm -rf /var/lib/apt/lists/* \
    && tesseract --list-langs 2>/dev/null | grep -qx nld

# Upstream's documented rootless mode: svc-app-paperless:private-documents.
USER 3138:3203
HEALTHCHECK --interval=30s --timeout=10s --start-period=120s --retries=5 \
    CMD ["curl", "--fail", "--silent", "--show-error", "--max-time", "5", "http://127.0.0.1:8000/accounts/login/"]
