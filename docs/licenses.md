# Third-party licences and kernel provenance

Flrone is distributed under the GNU General Public License, version 3 (see the
repository-root `LICENSE`). The embedded sing-box kernel (`libthrone.so`) is a
derivative of several upstream GPL-3.0 projects and carries one additional GPLv3
§7 term. The authoritative, itemised statement is the repository-root **`NOTICE`**;
this page summarises it so the chain is easy to audit.

## Kernel provenance chain (embedded as `libthrone.so`)

| Layer | Project | Licence |
|---|---|---|
| Base / upstream | `sagernet/sing-box` (SagerNet/sing-box) | GPL-3.0 |
| Bridge host | `throneproj/Throne` (commit `8cf3333e`): the checkout the bridge is applied to | GPL-3.0 |
| Kernel (the only one) | `MiChongs/sing-box` v1.15.0-beta.3-xiaobaf14g.1 (`72913052`), used as published: a SagerNet 1.15.0-beta.3 base + MiChongs REALITY / XHTTP / VLESS-encryption | GPL-3.0 + additional term |
| uTLS fork | `MiChongs/utls` (fork of refraction-networking/utls), a Go module dependency of the kernel | BSD-3-Clause |

Remaining Go module dependencies (quic-go, sing-quic, sing-anytls, sing-snell,
cloudflare/circl, and others) are used unmodified at their pinned versions under
each project's own upstream licence. sing, sing-tun, wireguard-go and tailscale
come from the MiChongs and reF1nd forks as published Go modules.

## Additional GPLv3 §7 term carried by the kernel forks

> In addition, no derivative work may use the name or imply association
> with this application without prior consent.

This restriction travels with the kernel source and with every binary that embeds
it (the APK and `libthrone.so`). Flrone reproduces it in `NOTICE` so binary-only
distributions can satisfy it.

## Where this is surfaced

- Repository root: `LICENSE` (verbatim GPLv3) and `NOTICE` (full third-party statement).
- App About page: the **GPL-3.0** pill opens the bundled licence texts, and the
  **Kernel & third-party licenses** section lists the same chain with links; both
  are kept in step with `NOTICE`.
- Flutter bundled texts: `flutter/assets/licenses/`.
- Release assets: `LICENSE` and `NOTICE` are shipped next to the APK by the release path.

Flrone is an independent fork; it is not affiliated with, authorised by, sponsored
by, or endorsed by any upstream project or author named above.