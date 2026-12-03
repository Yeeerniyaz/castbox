# Code Signing Policy

Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

## Project Information

- **Project:** Castbox Remote Desktop
- **Repository:** https://github.com/Yeeerniyaz/castbox
- **Homepage:** https://castbox.yeee.kz
- **License:** GNU Affero General Public License v3.0 (AGPL-3.0), OSI-approved open-source license (`LICENCE`)

## Team Roles

- **Committers & Reviewers:** `@Yeeerniyaz`
- **Signing Approvers:** `@Yeeerniyaz`

All code changes are committed to the public repository and reviewed before release tagging. Only designated Approvers may approve signing requests in SignPath.

## Build and Signing Process

- All official Windows release artifacts (`.msi`, `.exe`) are built exclusively from tagged commits in this public GitHub repository using GitHub Actions.
- Signing requests are submitted automatically from GitHub Actions (`signpath/github-action-submit-signing-request`) and require manual approval by a Signing Approver in the SignPath dashboard before a signed binary is published to GitHub Releases.
- Private signing keys are never stored in the repository or on developer machines; they remain inside SignPath Foundation's HSM.

## Privacy Policy

Castbox Remote Desktop does not transfer any personal data, telemetry, analytics, or user files to third parties, and requires no user accounts or registration. Full privacy policy: https://castbox.yeee.kz/privacy

## Security & Vulnerability Reporting

If you discover a security issue, please report it via GitHub Issues or contact the maintainer listed in `README.md`.
