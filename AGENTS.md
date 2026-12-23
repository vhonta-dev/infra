# Infrastructure repository guidance

## Private administrative access

Administrative access through the VPN is private. Treat its operational details as confidential in this public repository and the public shared OpenSpec store.

- Describe public requirements in terms of intended access, isolation, authentication and observable acceptance criteria. Keep concrete private hostnames, addresses, routes, peer identities, access rules, deployment procedures and verification evidence in protected local inventory.
- Before working on VPN access, private DNS or private administrative TLS, read the root-level `wireguard-admin.local.md` and `private-infrastructure-dns-proposal.local.md` as relevant. These gitignored files contain the maintainer's detailed context. If they are unavailable, ask the maintainer for the relevant private context.
- Keep detailed plans and operational records in `*.local.md` files with owner-only permissions. Keep credentials and key material in their designated credential stores. Check public specs, code contributions, pull request descriptions and CI output for confidential values before publication.
- For shared specifications, apply the same confidentiality rules in the `vhonta-dev-specs` store, including proposal, design, spec, task and archive artifacts.
