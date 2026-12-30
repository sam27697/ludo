# syntax=mirror.gcr.io/docker/dockerfile:1.7
#
# Build context is the repository root, not this directory -- the pub
# workspace root has to be present for `dart pub get` to resolve
# packages/ludo_server at all, because ludo_engine is a workspace sibling
# resolved by path from the root pubspec.yaml. Build with:
#
#   docker build -f packages/ludo_server/Dockerfile -t <tag> .
#
# from the repository root. deploy/ludo/deploy.sh does exactly this.

# ---- build stage ----------------------------------------------------------
# Full Dart SDK. Pinned by tag and digest to the exact toolchain this repo is
# developed and tested against (Dart 3.13.1, environment: sdk: ^3.5.0 in
# pubspec.yaml). The digest pin means this stays byte-identical even if the
# tag were ever repointed upstream; the tag is kept alongside it so a human
# reading this file does not have to resolve a hash to know what it is.
#
# Pulled from Google's Docker Hub mirror: the Hub refuses anonymous pulls
# from shared CI addresses with 429 (measured 2026-10-09, three runs), the
# mirror serves the same content, and the digest pin keeps the image
# byte-identical. The BuildKit frontend on line 1 uses the mirror for the
# same reason.
FROM mirror.gcr.io/library/dart:3.14.3-sdk@sha256:31b42c0bb0560957418577584c6f4d58f18dd418732a44e44e37b87799e67222 AS build

WORKDIR /workspace

# Manifests first, and the whole workspace's manifests before any source, so
# `pub get` resolves once and the layer caches on manifest changes only.
#
# This list is exactly the `workspace:` list in the root pubspec.yaml, no
# more and no less -- packages/ludo_client sits alongside these under
# packages/ but is not a workspace member (it is the Flutter app, resolved
# on its own) and must not be copied here. There is no way to derive this
# list from the manifest at COPY time without parsing YAML in a shell step,
# which trades a list a human can check by eye for a script that fails the
# same way this Dockerfile just did, only quietly. When a package joins or
# leaves the workspace in pubspec.yaml, add or remove its line here too.
COPY pubspec.yaml pubspec.lock ./
COPY packages/fair_dice/pubspec.yaml packages/fair_dice/pubspec.yaml
COPY packages/ludo_engine/pubspec.yaml packages/ludo_engine/pubspec.yaml
COPY packages/ludo_server/pubspec.yaml packages/ludo_server/pubspec.yaml

# --enforce-lockfile: the committed pubspec.lock is the single resolution
# for the whole workspace and the build fails rather than silently resolving
# something else if it and the manifests have drifted apart.
RUN dart pub get --enforce-lockfile

COPY packages/fair_dice packages/fair_dice
COPY packages/ludo_engine packages/ludo_engine
COPY packages/ludo_server packages/ludo_server

# Re-run against the now-complete source tree, --offline because nothing
# about the dependency set changed and this is not allowed to reach the
# network a second time; --enforce-lockfile again for the same reason as
# above.
RUN dart pub get --enforce-lockfile --offline

RUN dart compile exe packages/ludo_server/bin/server.dart -o /server

# ---- runtime stage ---------------------------------------------------------
# dart compile exe links against glibc; it is not a static binary, so a bare
# `scratch` stage will not start it without also carrying glibc and a
# handful of other shared objects into the image by hand. The Dart team
# documents doing exactly that: copying a `/runtime/` directory the SDK
# image ships out of the build stage onto `scratch`
# (https://github.com/dart-lang/dart-docker), and that does produce a
# runnable image around 10 MB -- but that image has no shell and no HTTP
# client, and this Dockerfile has to carry a HEALTHCHECK that makes a real
# HTTP request against the running process. Scratch cannot do that.
# debian:trixie-slim is the same distribution the SDK image's /runtime/
# files are extracted from, stays small, and gives HEALTHCHECK a shell and
# curl to work with. Also pinned by tag and digest.
FROM mirror.gcr.io/library/debian:trixie-slim@sha256:d7e12182ce18b85b93007c1dedf31f2d29e01ccf3182cc4017c709b6259bc132 AS runtime

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl; \
    rm -rf /var/lib/apt/lists/*

COPY --from=build /server /server

# /data/verify holds one JSON file per finished game (docs/VERIFY.md section
# 8), written by the process once it drops to 10001:10001 below, so the
# directory has to be owned by that uid:gid before USER takes effect --
# created any later and the process could not write to it. Compose mounts a
# named volume here per environment; an empty directory created by Docker for
# a fresh volume mount inherits the ownership and mode of the mount point that
# already existed in the image, which is the only reason creating it here
# (rather than leaving it to appear on first write) matters. 0700: only this
# uid needs to read these files, and they are the entire fairness record for
# every game the server has finished.
RUN mkdir -p /data/verify && chown 10001:10001 /data/verify && chmod 0700 /data/verify

# /data/strikes holds the strike store (order 684). Same reasoning as
# /data/verify above: created here, owned by 10001:10001 and 0700, so a fresh
# named volume inherits that ownership and the process can write to it.
RUN mkdir -p /data/strikes && chown 10001:10001 /data/strikes && chmod 0700 /data/strikes

# /data/accounts holds the optional Google account store (order 720, see
# docs/PROTOCOL.md 36.2; LUDO_ACCOUNT_DIR). Same reasoning as /data/strikes
# above: created here, owned by 10001:10001 and 0700, so a fresh named volume
# (account-data) inherits that ownership and the process can write to it.
RUN mkdir -p /data/accounts && chown 10001:10001 /data/accounts && chmod 0700 /data/accounts

# /data/admin holds the admin panel's settings.json and audit.jsonl (order
# 781, docs/PROTOCOL.md section 47; LUDO_ADMIN_DIR). Same reasoning as
# /data/accounts above: created here, owned by 10001:10001 and 0700, so a
# fresh named volume (admin-data) inherits that ownership and the process can
# write to it.
RUN mkdir -p /data/admin && chown 10001:10001 /data/admin && chmod 0700 /data/admin

# /data/photos holds the profile photos (order X308d, docs/PROTOCOL.md section
# 51; LUDO_PHOTO_DIR). Same reasoning as /data/accounts above: created here,
# owned by 10001:10001 and 0700, so a fresh named volume (photo-data) inherits
# that ownership and the process can write to it.
RUN mkdir -p /data/photos && chown 10001:10001 /data/photos && chmod 0700 /data/photos

# The server's own counts (docs/PROTOCOL.md section 54), for the same reason.
RUN mkdir -p /data/metrics && chown 10001:10001 /data/metrics && chmod 0700 /data/metrics

# Rootless Docker on the deploy host already maps this container's root to
# an unprivileged host uid, so this is defence in depth rather than the only
# defence. A fixed, unused numeric uid:gid; no /etc/passwd entry is needed
# for the process to run as it, and none is created.
USER 10001:10001

ENV PORT=8080
EXPOSE 8080

# GET /health reports 200 with a JSON body only once the process is bound,
# serving its request pipeline, and answering as itself -- not merely that
# something is listening on the port. This checks the exact status code, not
# merely that curl connected, so a proxy or stub answering on the port with
# something else still fails the check.
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD ["/bin/sh", "-c", "code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/health) && [ \"$code\" = \"200\" ]"]

ENTRYPOINT ["/server"]
