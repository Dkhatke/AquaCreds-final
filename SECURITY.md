# Security policy

AquaCreds is a student-built MVP. It runs on a local test chain with synthetic data and is not yet
hosted, so there is no production deployment to attack. Reports about the code are still welcome.

## Reporting a vulnerability

Please **do not open a public issue** for a security problem.

Use GitHub's private reporting: on the repository page choose **Security → Report a vulnerability**.
That sends the report only to the maintainers. If that option is not shown, open a public issue that says
only "security contact requested" (no details) and a maintainer will arrange a private channel.

Helpful details: what you found, the affected file or endpoint, steps to reproduce, and the commit you
tested. Never include real credentials or personal data.

## What is in scope

- The API (`services/api`), worker (`services/worker`) and shared packages (`packages/`).
- Authentication, roles, MFA, rate limits, the demo-mode boundary, signed tile URLs and the audit log.
- The smart contracts in `contracts/` and the relayer that signs transactions.
- The web console (`apps/web`) and mobile app (`apps/mobile`), including the cookie and CSRF handling.
- Secrets or private data committed to the repository (it is public).

Out of scope: findings that need a leaked secret that is not in the repo, denial of service by sheer
volume, and issues in third-party services we only use (report those upstream).

## What to expect

This is a small project, so responses are best effort and there is no service-level promise. A report
will be acknowledged, assessed, and fixed through a normal pull request. Dependency advisories are
checked automatically in CI (pip-audit, Trivy, gitleaks).

## Supported versions

Only the `main` branch is supported. Nothing here issues real carbon credits, and every figure is an
estimate pending accredited verification.
