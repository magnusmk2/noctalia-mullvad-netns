# Security policy

## Supported versions

Security fixes are made against the latest published release. Users should
update to that release before reporting a vulnerability.

## Reporting a vulnerability

Please use GitHub's **Report a vulnerability** feature on this repository so
the report is sent privately. Do not put exploit details in a public issue.
If private reporting is unavailable, contact the maintainer through the
GitHub profile associated with this repository and ask for a private channel.

Never include WireGuard private keys, account numbers, or full `.conf` files in
a report or issue.

This project has two parts. The Noctalia plugin is trusted local code that
reads world-readable status files and invokes the backend through a narrow
sudoers rule. The backend is a root-owned script that manages a network
namespace and nftables rules, and it makes network requests to Mullvad's public
relay list. Its configuration holds the WireGuard private key, which must stay
root-only (mode 0600) and is never published by this repository.
