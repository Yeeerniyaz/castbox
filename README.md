# CastBox Remote Desktop

Open-source, fast, and secure remote desktop client for **Windows**, **Linux**, and **Android** — no accounts or registration required.

Быстрый и защищённый удалённый рабочий стол для **Windows**, **Linux** и **Android** без регистрации и аккаунтов.

> **Upstream Attribution:** CastBox is **Based on RustDesk, licensed under GNU AGPL-3.0**.
> Upstream project: [https://github.com/rustdesk/rustdesk](https://github.com/rustdesk/rustdesk).
> All original RustDesk copyright notices and the [LICENCE](LICENCE) file (GNU AGPL-3.0) are preserved.

## What CastBox Changes (Diff vs Upstream RustDesk)

- **Accountless License Key System:** License keys (`CBX-XXXX-XXXX-XXXX`) without user accounts or cloud login; keys are stored as SHA-256 hashes, bound to device HWID, with self-service rebind and admin-controlled lifecycle.
- **Mesh P2P on Headscale:** Integrated WireGuard-based Mesh P2P transport backed by Headscale with server-issued ephemeral authentication keys (`/api/mesh/enroll`) for reliable NAT traversal.
- **HWID / Trial & Server-Side Control Plane Gate:** Hardware-bound device identification (`hwid`), server-managed trial and quota enforcement, and centralized Control Plane validation before session establishment.
- **Manual Payment Orders:** Accountless manual order flow (`ORD-XXXX`) via the website and Control Plane API with dynamic tariffs, payment instructions, and order status tracking.

## Features / Возможности

- **Official Website & Downloads:** [https://castbox.nrty.dev](https://castbox.nrty.dev)
- **Direct P2P + Mesh + LAN Connectivity:** UDP/TCP/IPv6 hole-punching, Headscale Mesh P2P, WebRTC, and direct LAN access with automatic relay fallback.
- **Privacy First:** End-to-end encrypted connections, no cloud accounts, local device list with custom names and categories. See [Privacy Policy](https://castbox.nrty.dev/privacy).
- **Cross-Platform:** Windows 10/11 (x64 MSI), Android (ARM64 APK), and Linux (Ubuntu/Debian `.deb` with `castbox.service`).

## Code Signing Policy

Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

See [CODE_SIGNING_POLICY.md](CODE_SIGNING_POLICY.md) for full details on roles, build provenance, and privacy.

## License

Based on [RustDesk](https://github.com/rustdesk/rustdesk), licensed under the **GNU Affero General Public License v3.0 (GNU AGPL-3.0)** — see [LICENCE](LICENCE).
