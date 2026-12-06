# Railpowered: one Minecraft server, a sleep proxy and a web dashboard.
#
# Two stages:
#   jre      downloads the pinned Eclipse Temurin JREs (8, 17, 21, 25) and checks
#            each tarball against Adoptium's published SHA-256.
#   runtime  Ubuntu 24.04 with Python 3.12 (stdlib only), tini and the app.
#
# The JREs come from tarballs, not from the eclipse-temurin images, because
# copying /opt/java out of those images hit overlayfs whiteout errors on some
# builders. Extracting into a fresh stage of our own avoids that.
#
# To bump a JRE, run `python3 .github/scripts/jre_versions.py --write`
# (a weekly workflow opens an issue when a newer GA release exists).

FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS jre

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Packages are not version-pinned, so every build gets Ubuntu's security fixes.
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*

# Release names as the Adoptium API reports them (release_name), plus the
# SHA-256 of each Linux JRE tarball for x64 (amd64) and aarch64 (arm64).
ARG JRE8_RELEASE=jdk8u514-b01
ARG JRE8_SHA256_AMD64=b3e38dc60261a548fe83d297bf6faf7880f1b84f7d48e5741f3c6f3c3021cd4d
ARG JRE8_SHA256_ARM64=5669548cd06075421e2c1f8c9e9430f4f5c25179f1a72ed3bb25358f8070ad74
# Java 17: what Mojang declares for 1.17-1.20.4; older Forge/ModLauncher
# builds for those versions refuse to start on Java 21.
ARG JRE17_RELEASE=jdk-17.0.21.1+2
ARG JRE17_SHA256_AMD64=5a092a0bc21de4c3d855480edd7945be9cfe157b38cdb84dac280511893bb009
ARG JRE17_SHA256_ARM64=ed968eb2cde06ba38c3d957956cab7faced9181aaeebed4904f89e2e6efa8d11
ARG JRE21_RELEASE=jdk-21.0.13.1+2
ARG JRE21_SHA256_AMD64=18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0
ARG JRE21_SHA256_ARM64=52bc58323d9266538a6361a3cf8365fc1186dd9510d7f33f623681c4aabb7e72
ARG JRE25_RELEASE=jdk-25.0.5.1+2
ARG JRE25_SHA256_AMD64=2edef9e4f81ec5ee426d023336d4cfbd7b4644e99884e7a73a6a867b70b17acf
ARG JRE25_SHA256_ARM64=c6161dcfb365024fbfbcda265343d562d6f821c78dd8e7aeaeaf294893f6ff8b
# Set by BuildKit for the platform being built; Railway builds amd64.
ARG TARGETARCH

# The SHELL above is bash, so ${release//+/%2B} is fine.
# hadolint ignore=SC3060
RUN set -eu; \
    case "${TARGETARCH:-amd64}" in \
      amd64) arch=x64;     sha8="$JRE8_SHA256_AMD64"; sha17="$JRE17_SHA256_AMD64"; sha21="$JRE21_SHA256_AMD64"; sha25="$JRE25_SHA256_AMD64" ;; \
      arm64) arch=aarch64; sha8="$JRE8_SHA256_ARM64"; sha17="$JRE17_SHA256_ARM64"; sha21="$JRE21_SHA256_ARM64"; sha25="$JRE25_SHA256_ARM64" ;; \
      *) echo "Unsupported architecture: ${TARGETARCH:-}" >&2; exit 1 ;; \
    esac; \
    fetch() { \
      local major="$1" release="$2" sha="$3"; \
      local url="https://api.adoptium.net/v3/binary/version/${release//+/%2B}/linux/${arch}/jre/hotspot/normal/eclipse"; \
      echo "Fetching Temurin ${release} (${arch})"; \
      curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 -o "/tmp/jre${major}.tar.gz" "$url"; \
      echo "${sha}  /tmp/jre${major}.tar.gz" | sha256sum -c -; \
      mkdir -p "/opt/java/${major}"; \
      tar -xzf "/tmp/jre${major}.tar.gz" -C "/opt/java/${major}" --strip-components=1 --no-same-owner; \
      rm -f "/tmp/jre${major}.tar.gz"; \
      "/opt/java/${major}/bin/java" -version; \
    }; \
    fetch 8 "$JRE8_RELEASE" "$sha8"; \
    fetch 17 "$JRE17_RELEASE" "$sha17"; \
    fetch 21 "$JRE21_RELEASE" "$sha21"; \
    fetch 25 "$JRE25_RELEASE" "$sha25"


FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS runtime

# python3: the manager (stdlib only, 3.12 on Ubuntu 24.04).
# ca-certificates: HTTPS to Mojang, Fabric, Forge and Modrinth at runtime.
# tini: PID 1, forwards SIGTERM to the manager and reaps orphaned processes.
# setpriv (util-linux, already in the base image) drops root in start.sh.
# hadolint ignore=DL3008
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates python3 tini \
 && rm -rf /var/lib/apt/lists/*

# Minecraft and the dashboard run as this unprivileged user. Ubuntu's stock
# "ubuntu" user owns uid 1000, so it is replaced.
RUN if id -u ubuntu >/dev/null 2>&1; then userdel --remove ubuntu || true; fi \
 && groupadd --gid 1000 minecraft \
 && useradd --uid 1000 --gid minecraft --home-dir /home/minecraft --create-home \
      --shell /usr/sbin/nologin minecraft

COPY --from=jre /opt/java /opt/java

# Declared after the apt layers so a JRE bump does not invalidate them.
ARG JRE8_RELEASE=jdk8u514-b01
ARG JRE17_RELEASE=jdk-17.0.21.1+2
ARG JRE21_RELEASE=jdk-21.0.13.1+2
ARG JRE25_RELEASE=jdk-25.0.5.1+2

LABEL org.opencontainers.image.title="Railpowered" \
      org.opencontainers.image.description="One-click Railway template for a Minecraft server that sleeps when empty, wakes when a friend joins, and comes with a web dashboard." \
      org.opencontainers.image.source="https://github.com/rndaom/Railpowered" \
      org.opencontainers.image.url="https://github.com/rndaom/Railpowered" \
      org.opencontainers.image.documentation="https://github.com/rndaom/Railpowered#readme" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.base.name="docker.io/library/ubuntu:24.04" \
      railpowered.jre8="${JRE8_RELEASE}" \
      railpowered.jre17="${JRE17_RELEASE}" \
      railpowered.jre21="${JRE21_RELEASE}" \
      railpowered.jre25="${JRE25_RELEASE}"

ENV JAVA_8_HOME=/opt/java/8 \
    JAVA_17_HOME=/opt/java/17 \
    JAVA_21_HOME=/opt/java/21 \
    JAVA_25_HOME=/opt/java/25 \
    JAVA_HOME=/opt/java/25 \
    PATH="/opt/java/25/bin:${PATH}" \
    PYTHONUNBUFFERED=1

WORKDIR /server

# App code stays root-owned and read-only to the minecraft user. Everything
# the server writes lives on the volume at /server/data.
COPY manager.py installer.py server.properties start.sh ./
COPY mc_host/ mc_host/
COPY web/ web/

RUN chmod 0755 start.sh \
 && python3 -m compileall -q manager.py installer.py mc_host \
 && mkdir -p /server/data

# 8080: dashboard and /health. 25565: Minecraft (sleep proxy while asleep).
EXPOSE 8080 25565

# The container starts as root only so start.sh can hand an existing,
# root-owned Railway volume to the minecraft user; it then drops privileges
# with setpriv before starting Python. See start.sh.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/server/start.sh"]

# Railway passes its RAILWAY_* variables to builds that declare them. Kept last
# so a new commit only changes this metadata layer.
ARG RAILWAY_GIT_COMMIT_SHA=
LABEL org.opencontainers.image.revision="${RAILWAY_GIT_COMMIT_SHA}"
