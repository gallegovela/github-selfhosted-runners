# Self-hosted GitHub Actions runner image for pipeline stages that run
# Claude and/or build and test a branch in containers. The same image is
# deployed on every server; what each one is for (development/build,
# tests...) is decided by RUNNER_NAME/RUNNER_LABELS in that server's .env
# -- see spec/runner-claude.md.
#
# Carries the docker CLI but no dockerd and no host socket: the CLI talks
# to the `claude-dind` sidecar (Docker-in-Docker) through DOCKER_HOST (a
# unix socket on a shared volume), set in docker-compose.yml, isolated from the host's dockerd and from
# whatever the deploy-docker runner has deployed there.
#
# State that must come in as a volume, never baked into this image:
#   - the GitHub App private key (.pem) the entrypoint uses to register
#     this as an organization runner
#
# claude itself authenticates via CLAUDE_CODE_OAUTH_TOKEN, set as a
# workflow-level env var from the CLAUDE_CODE_OAUTH_TOKEN organization
# secret (see issue-pipeline.yml in the repo that uses this runner) --
# a long-lived token from `claude setup-token`, not an interactive
# browser login, so no ~/.claude session needs to survive container
# recreations.

# Resolves the latest actions/runner release at build time: GitHub stops
# sending jobs to runners that fall too far behind, so a pinned version
# would expire. ADD re-fetches this URL on every build, and the main stage
# copies only the resulting URL + checksum, so its cache is invalidated
# just when there is a new release.
FROM ubuntu:24.04 AS runner-release
ARG RUNNER_ARCH=x64
RUN apt-get update && apt-get install -y --no-install-recommends jq \
    && rm -rf /var/lib/apt/lists/*
ADD https://api.github.com/repos/actions/runner/releases/latest /release.json
# Fails the build if the asset or its published sha256 is missing.
RUN jq -er --arg arch "$RUNNER_ARCH" \
      '(.tag_name | ltrimstr("v")) as $v \
       | .assets[] | select(.name == "actions-runner-linux-\($arch)-\($v).tar.gz") \
       | select((.digest // "") | startswith("sha256:")) \
       | "RUNNER_URL=\(.browser_download_url)\nRUNNER_SHA256=\(.digest | ltrimstr("sha256:"))"' \
      /release.json > /runner-release.env

FROM ubuntu:24.04

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      git \
      jq \
      openssl \
    && rm -rf /var/lib/apt/lists/*

# GitHub CLI from its own official apt repo (the Ubuntu-bundled gh
# package lags behind; this workflow relies on current `gh` behavior).
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# docker CLI + buildx + compose plugin from Docker's own official apt repo
# (same source as deploy-docker/Dockerfile). The compose plugin must be
# >= 2.24.4: consumer test stacks use `ports: !reset []`. No `docker`
# group needed: the sidecar gives its socket to gid 1001 (`runner`).
RUN curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list \
    && apt-get update && apt-get install -y --no-install-recommends \
      docker-ce-cli \
      docker-buildx-plugin \
      docker-compose-plugin \
    && rm -rf /var/lib/apt/lists/*

# The runner refuses to configure/run as root -- deliberately not
# overriding that with RUNNER_ALLOW_RUNASROOT. uid/gid pinned (not left
# to useradd's default) so the host secrets directory can be chowned to
# a stable, known id -- see README's "Estado y secretos" section.
RUN useradd -m -s /bin/bash -u 1001 -U runner
USER runner
WORKDIR /home/runner

COPY --from=runner-release /runner-release.env /tmp/runner-release.env
RUN . /tmp/runner-release.env \
    && curl -fsSL -o actions-runner.tar.gz "$RUNNER_URL" \
    && echo "${RUNNER_SHA256}  actions-runner.tar.gz" | sha256sum -c - \
    && mkdir actions-runner && tar xzf actions-runner.tar.gz -C actions-runner \
    && rm actions-runner.tar.gz

# Pre-create _work owned by runner: docker-compose.yml mounts the
# runner-work volume here, and an empty named volume is populated from
# whatever's already at that path in the image. Without this, Docker
# creates it as root on first mount and the runner (uid 1001) can't
# write _tool/_temp/etc under it.
RUN mkdir -p actions-runner/_work

# installdependencies.sh needs root (apt-get); everything else in this
# image runs as `runner`.
USER root
RUN /home/runner/actions-runner/bin/installdependencies.sh \
    && rm -rf /var/lib/apt/lists/*
USER runner

# Native claude CLI -- curl -fsSL https://claude.ai/install.sh | bash
# is the current official install method (confirmed against the real
# install.sh when this Dockerfile was written), lands in ~/.local/bin.
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="/home/runner/.local/bin:${PATH}"

COPY --chown=runner:runner entrypoint.sh /home/runner/entrypoint.sh
RUN chmod +x /home/runner/entrypoint.sh

ENTRYPOINT ["/home/runner/entrypoint.sh"]
