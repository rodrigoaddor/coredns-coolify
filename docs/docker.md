# Docker deployment

This repository is a CoreDNS plugin, not a standalone DNS server. The Dockerfile
builds CoreDNS from source and registers `github.com/rodrigoaddor/coredns-coolify`
in `plugin.cfg` immediately before `hosts`. The final image contains only the
static CoreDNS executable, the CA certificate bundle needed for HTTPS requests
to Coolify, and an empty persistent-data directory.

## Quick start with Docker Compose

1. Copy `docker/.env.example` to `.env` and set `COOLIFY_API_TOKEN` to a Coolify API
token with API access enabled.
2. Edit `docker/Corefile`: replace `https://coolify.example.com` with your
   Coolify URL. By default, `servers auto` discovers all Coolify servers.
   Alternatively, comment out `servers auto` and add one or more explicit
   `server UUID [TARGET]` directives.
3. Check the `forward` upstream resolvers at the end of the Corefile and replace
them if required by your environment.
4. Start the service:

   ```sh
   docker compose up -d --build
   ```

5. Follow startup and discovery logs:

   ```sh
   docker compose logs -f coredns
   ```

6. Test a hostname discovered from Coolify:

   ```sh
   dig @127.0.0.1 app.example.com A
   dig @127.0.0.1 app.example.com AAAA
   ```

The Compose file publishes both UDP and TCP port 53. The host must have these
ports available. On systems where a local resolver already binds port 53, stop
or reconfigure that resolver, or change the host-side port mapping (for example,
`1053:53/udp` and `1053:53/tcp`) and query with `dig -p 1053`.

## Configuration

The supplied Corefile enables:

- `servers auto` to discover Coolify servers through the API;
- `persist /data/coolify.json` to retain the last successful discovery snapshot
  across container recreation and temporary API outages;
- `health` and `ready` endpoints on ports 8080 and 8181;
- `forward` for names not answered by the Coolify plugin.

The `coolify` plugin configuration is documented in the project README. In
particular, `connect_host` is useful when the Coolify API hostname would
otherwise resolve through this CoreDNS instance. If Coolify runs on the same
Docker host, uncomment `connect_host host.docker.internal` in `docker/Corefile`;
the Compose file already maps that hostname to the Docker host gateway.

The `publish` directive is optional. It publishes the dashboard hostname from
the Coolify URL at the specified target. The target must be a valid IP address
or hostname and the dashboard hostname must be inside the CoreDNS server block
zone.

Discovery data is stored in the named `coolify-data` volume. Back it up if the
restored snapshot is operationally important. To remove it deliberately:

```sh
docker compose down
docker volume rm coredns-coolify_coolify-data
```

Do not remove the volume during a routine upgrade.

## Build configuration

The Dockerfile accepts these build arguments:

| Argument | Default | Purpose |
| --- | --- | --- |
| `GO_VERSION` | `1.27.4` | Go toolchain used for the build |
| `COREDNS_VERSION` | `v1.14.7` | CoreDNS source tag |
| `COOLIFY_VERSION` | `v1.5.1` | Plugin module version requirement; the checked-out source is used via a local module replacement |

The plugin README currently documents Go 1.26.7 or later and says it was tested
with CoreDNS v1.14.7. The Docker build pins Go 1.27.4 and uses that documented
CoreDNS compatibility baseline by default. To try a newer CoreDNS release,
change `COREDNS_VERSION` in `.env` and rebuild:

```sh
docker compose build --no-cache coredns
docker compose up -d
```

The binary is built with `CGO_ENABLED=0`, `-trimpath`, `-buildvcs=false`,
`-s -w`, and the `netgo,osusergo` build tags. BuildKit caches Go modules and
compiler outputs. No compiler, shell, package manager, or git client is present
in the runtime image.

## Supported architectures

The release workflow publishes a multi-platform OCI image for:

- `linux/amd64`
- `linux/arm64`
- `linux/arm/v7`

A local `docker compose build` builds for the current Docker platform. To build
additional targets manually, use Buildx, for example:

```sh
docker buildx build \
  --platform linux/amd64,linux/arm64,linux/arm/v7 \
  --build-arg GO_VERSION=1.27.4 \
  --build-arg COREDNS_VERSION=v1.14.7 \
  --build-arg COOLIFY_VERSION=v1.5.1 \
  -t ghcr.io/rodrigoaddor/coredns-coolify:local \
  --push .
```

## Release images on GitHub

`.github/workflows/release-container.yml` runs when a `v*` tag is pushed. It
uses QEMU and Docker Buildx to build all supported architectures and publishes
the manifest list to GitHub Container Registry (GHCR):

- `ghcr.io/rodrigoaddor/coredns-coolify:<tag>`
- `ghcr.io/rodrigoaddor/coredns-coolify:latest`

The workflow builds the source corresponding to the pushed tag and passes that
tag as `COOLIFY_VERSION`. GitHub Actions uses the repository-provided
`GITHUB_TOKEN`; no personal access token is required. Ensure Actions has
permission to write packages. After the first publish, set the GHCR package to
Public in the package settings if it should be pullable without authentication.

To deploy the published image without building locally, remove the `build:`
section from `compose.yaml`, set `IMAGE_TAG` in `.env` to the desired release tag,
and run:

```sh
docker compose pull
docker compose up -d
```

The separate `ci.yml` workflow runs the race-enabled Go tests and `go vet` on
pushes to `main` and pull requests.

## Runtime hardening

The runtime image is based on `scratch`, runs as UID/GID `10001`, uses a
read-only root filesystem, drops all Linux capabilities except
`NET_BIND_SERVICE`, and enables `no-new-privileges`. The `/data` volume remains
writable for the persistence file. The CA bundle is copied from the builder so
TLS certificate validation for the Coolify HTTPS API continues to work.

The image intentionally does not include a shell, `curl`, `dig`, or a package
manager. Use host-side tools such as `dig` for DNS checks and `docker compose
logs` for logs.
