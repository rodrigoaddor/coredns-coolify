# Linux host integration with `systemd-resolved` (Split DNS)

CoreDNS Coolify can be used with [`systemd-resolved`](https://www.freedesktop.org/software/systemd/man/latest/systemd-resolved.service.html) to provide split-DNS resolution on Linux hosts. This is useful when Coolify-managed applications should resolve only through a private DNS server, while all other domains continue to use the host's normal DNS configuration.

This setup can complement VPN, overlay-network, and Zero Trust environments built with tools such as Defguard, Tailscale, NetBird, ZeroTier, Pangolin, Twingate, Firezone, OpenZiti, Netmaker, Pritunl Zero, and Cloudflare Access. The network client provides private connectivity; CoreDNS Coolify supplies DNS records for the applications managed by Coolify.

Coolify manages application domains and provides an API for discovering them, but it is not a private authoritative DNS service for a LAN or VPN namespace. CoreDNS fills that role by discovering the configured application domains through the Coolify API and answering queries for the zones configured in its Corefile. No public DNS records need to be created for this private namespace. Keep the CoreDNS listener reachable only from the networks that should be able to resolve it.

For background on split DNS, see [Fedora Magazine: systemd-resolved and Split DNS](https://fedoramagazine.org/systemd-resolved-introduction-to-split-dns/).

## Choose a private DNS namespace

Use a reserved namespace intended for private use, or a subdomain of a public domain that you control. Avoid inventing an arbitrary top-level domain: it may conflict with a future or existing DNS use, and queries can leak to public resolvers if local routing is not configured correctly.

| Namespace | Intended use | Guidance |
|---|---|---|
| `.internal` | Private-use networks | Recommended for general private namespaces. ICANN permanently reserved `.INTERNAL` from delegation in the DNS root zone for private-use applications. |
| `home.arpa` | Residential home networks | Use for home-network naming as specified by [RFC 8375](https://www.rfc-editor.org/rfc/rfc8375). |
| `.test`, `.example`, `.invalid` | Testing, documentation, and intentionally invalid names | Reserved special-use names; useful for examples and tests, not normal production service naming. |
| `.local` | Multicast DNS (mDNS) | Avoid for conventional unicast DNS. `.local` has special mDNS behavior defined by [RFC 6762](https://www.rfc-editor.org/rfc/rfc6762). |
| `.localhost` | Loopback names | Reserved for local loopback; do not use for services hosted on another machine. |
| `.onion` | Tor onion services | Reserved for Tor; use only for services in the Tor namespace. |
| `.alt` | Alternative namespaces | A special-use name defined by [RFC 9476](https://www.rfc-editor.org/rfc/rfc9476), intended for alternative naming systems rather than ordinary private DNS. |

See the [IANA Special-Use Domain Names registry](https://www.iana.org/assignments/special-use-domain-names), [RFC 2606](https://www.rfc-editor.org/rfc/rfc2606), and the [ICANN resolution reserving `.INTERNAL`](https://www.icann.org/en/board-activities-and-meetings/materials/approved-resolutions-special-meeting-of-the-icann-board-29-07-2024-en) for the relevant reservations and their intended purposes.

The examples below use `example.internal`. Replace it with the namespace selected for your environment.

## 1. Configure CoreDNS

Create a CoreDNS server block for the private zone:

```corefile
example.internal:53 {
    errors

    coolify https://coolify.example.com {
        token_env COOLIFY_API_TOKEN
        servers auto
        ttl 60
    }
}
```

The `servers auto` directive discovers Coolify servers through the API. You can use explicit `server` directives instead when you want to limit discovery to specific servers; see the [main configuration documentation](../README.md#configuration) for all available options.

Make the API token available to the CoreDNS process through the `COOLIFY_API_TOKEN` environment variable. Do not place the token directly in the Corefile or commit it to source control.

Configure application domains in Coolify using names in the private namespace, for example:

- `grafana.example.internal`
- `git.example.internal`
- `auth.example.internal`

CoreDNS must be reachable from the Linux host at a stable address. In this guide, `192.0.2.53` is used as a documentation address; replace it with the actual address of your CoreDNS server. The server must accept both UDP and TCP traffic on port `53`.

## 2. Configure `systemd-resolved`

The following example assumes:

- VPN interface: `vpn0`
- CoreDNS server: `192.0.2.53`
- Private DNS namespace: `example.internal`

Run these commands on the Linux host:

```bash
sudo resolvectl dns vpn0 192.0.2.53
sudo resolvectl domain vpn0 '~example.internal'
sudo resolvectl default-route vpn0 no
```

Replace `vpn0` with the actual VPN or overlay interface name (for example, `wg0` or `tailscale0`) and replace the documentation IP with the reachable CoreDNS address.

The `~example.internal` value is a **routing-only domain**. It tells `systemd-resolved` to send queries for `example.internal` and all of its subdomains to the DNS server configured on `vpn0`. It does not add a search suffix to short, unqualified names.

Setting `default-route` to `no` prevents this link from being selected for DNS queries that do not match one of its routing domains. Other queries continue to use the host's other eligible DNS links or its global DNS configuration. This preserves the host's normal DNS path for unrelated domains.

These `resolvectl` settings are runtime-only. They may be lost when the interface disconnects, reconnects, or is reconfigured by the network manager.

## 3. Verify the configuration

Inspect the DNS settings for the VPN interface:

```bash
resolvectl status vpn0
```

Resolve a private Coolify application and a public domain:

```bash
resolvectl query grafana.example.internal
resolvectl query google.com
```

The private name should be resolved through the DNS server assigned to `vpn0`. The public name should continue through the host's normal DNS configuration. `resolvectl query` reports the protocol and DNS server used for the lookup, which helps verify the routing decision.

To remove the runtime settings applied to the interface and restore its automatically managed configuration, run:

```bash
sudo resolvectl revert vpn0
```

## 4. Make the configuration persistent

For persistent split-DNS configuration, configure the DNS server and routing-only domain in the component that manages the interface:

- **NetworkManager:** configure the connection's DNS server and DNS search/routing domain (`~example.internal`) in the connection profile. Apply the settings to the VPN connection rather than changing the host-wide DNS configuration. Be careful not to overwrite DNS settings intentionally supplied by the VPN client.
- **systemd-networkd:** configure `DNS=192.0.2.53`, `Domains=~example.internal`, and `DNSDefaultRoute=no` in the matching `.network` file.
- **VPN or overlay client:** when supported, prefer its native per-interface DNS or split-DNS settings. This is often the most reliable option because the client can apply and remove DNS settings with the tunnel lifecycle.

The exact persistent configuration depends on the Linux distribution, network manager, and VPN client. Avoid configuring the same interface independently through multiple network managers.

## Network and security requirements

- The CoreDNS server address must be reachable from the host through the VPN or other trusted network.
- Allow both UDP and TCP port `53` between the host and CoreDNS. TCP is required for DNS responses that do not fit in a UDP response and for other DNS operations that use TCP.
- Restrict access to the CoreDNS listener to trusted networks. Split-DNS routing on the client does not, by itself, make a publicly reachable DNS server private.
- Do not publish private application records in public DNS unless that is an explicit requirement.
- Keep the Coolify API token in a secret or environment variable and limit its permissions according to your Coolify deployment's token model.

If private names fail to resolve, first check that the VPN interface is up, that `resolvectl status` shows the expected DNS server and `~example.internal` routing domain, and that UDP/TCP port `53` is reachable from the host.
