# Code Signing Policy

Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

## Project Information

- **Project:** CastBox Remote Desktop
- **Repository:** https://github.com/Yeeerniyaz/castbox
- **Homepage:** https://castbox.nrty.dev
- **Upstream Attribution:** Based on RustDesk, licensed under GNU AGPL-3.0 ([https://github.com/rustdesk/rustdesk](https://github.com/rustdesk/rustdesk))
- **License:** GNU Affero General Public License v3.0 (GNU AGPL-3.0), OSI-approved open-source license (`LICENCE`)

## Summary of CastBox Changes (Fork of RustDesk)

CastBox is a downstream fork of [RustDesk](https://github.com/rustdesk/rustdesk) (GNU AGPL-3.0) preserving all original RustDesk copyright headers and `LICENCE`. Key modifications introduced in CastBox:

- **Accountless License Key System:** License activation via keys without user accounts, SHA-256 key storage, and HWID binding/rebind.
- **Mesh P2P on Headscale:** WireGuard Mesh P2P networking powered by Headscale with server-issued ephemeral enrollment keys.
- **HWID / Trial & Server-Side Control Plane Gate:** Device HWID identification, trial management, and server-side Control Plane gating.
- **Manual Payment Orders:** Accountless manual ordering flow with dynamic billing configuration and order status verification.

## Team Roles

- **Committers & Reviewers:** `@Yeeerniyaz`
- **Signing Approvers:** `@Yeeerniyaz`

All code changes are committed to the public repository and reviewed before release tagging. Only designated Approvers may approve signing requests in SignPath.

## Build and Signing Process

- All official Windows release artifacts (`.msi`, `.exe`) are built exclusively from tagged commits in this public GitHub repository using GitHub Actions.
- Signing requests are submitted automatically from GitHub Actions (`signpath/github-action-submit-signing-request`) and require manual approval by a Signing Approver in the SignPath dashboard before a signed binary is published to GitHub Releases.
- Private signing keys are never stored in the repository or on developer machines; they remain inside SignPath Foundation's HSM.

## Privacy Policy

CastBox Remote Desktop does not transfer any personal data, telemetry, analytics, or user files to third parties, and requires no user accounts or registration. Full privacy policy: https://castbox.nrty.dev/privacy

## Security & Vulnerability Reporting

If you discover a security issue, please report it via GitHub Issues or contact the maintainer via the official website (`https://castbox.nrty.dev`).
