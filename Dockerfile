# syntax=docker/dockerfile:1.7

# Pin toolchain and CoreDNS versions for reproducible builds.
ARG GO_VERSION=1.27.4
ARG COREDNS_VERSION=v1.14.7
ARG COOLIFY_VERSION=v1.5.1

# Build on the native BuildKit platform, cross-compile for TARGETARCH.
FROM --platform=$BUILDPLATFORM golang:${GO_VERSION}-bookworm AS builder

ARG GO_VERSION
ARG COREDNS_VERSION
ARG COOLIFY_VERSION
ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT

ENV GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org,direct \
    GOSUMDB=sum.golang.org

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src

# Build a custom CoreDNS binary with the Coolify plugin registered in
# CoreDNS' plugin chain immediately before hosts.
RUN git clone --depth 1 --branch "${COREDNS_VERSION}" \
      https://github.com/coredns/coredns.git /src/coredns

# Use the source checked out by the caller (for example, the release tag),
# rather than downloading a potentially different plugin revision.
COPY . /src/plugin

WORKDIR /src/coredns

RUN set -eux; \
    grep -q '^hosts:hosts$' plugin.cfg; \
    if ! grep -q '^coolify:github.com/rodrigoaddor/coredns-coolify$' plugin.cfg; then \
      sed -i '/^hosts:hosts$/i coolify:github.com/rodrigoaddor/coredns-coolify' plugin.cfg; \
    fi; \
    go mod edit \
      -require="github.com/rodrigoaddor/coredns-coolify@${COOLIFY_VERSION}" \
      -replace="github.com/rodrigoaddor/coredns-coolify=/src/plugin"; \
    go generate coredns.go; \
    go mod tidy

RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    set -eux; \
    export CGO_ENABLED=0; \
    export GOOS="${TARGETOS:-linux}"; \
    export GOARCH="${TARGETARCH}"; \
    if [ "${TARGETARCH}" = "arm" ]; then \
      export GOARM="${TARGETVARIANT#v}"; \
    fi; \
    go build \
      -trimpath \
      -buildvcs=false \
      -tags=netgo,osusergo \
      -ldflags='-s -w -buildid=' \
      -o /out/coredns .

# Prepare only the files required by the runtime image.
RUN install -d -m 0755 /out/etc/ssl/certs \
    && install -d -o 10001 -g 10001 -m 0750 /out/data \
    && cp /etc/ssl/certs/ca-certificates.crt /out/etc/ssl/certs/ca-certificates.crt

# Minimal runtime: static CoreDNS binary, CA bundle and writable data dir.
FROM scratch AS runtime

COPY --from=builder --chown=10001:10001 /out/coredns /coredns
COPY --from=builder /out/etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=builder --chown=10001:10001 /out/data /data

ENV HOME=/tmp

USER 10001:10001

EXPOSE 53/udp 53/tcp 8080/tcp 8181/tcp

ENTRYPOINT ["/coredns"]
CMD ["-conf", "/etc/coredns/Corefile"]
