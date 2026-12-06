# Security Policy

## Threat Model

Miru is a multi-tenant time tracking, invoicing, expenses, and payroll web application. This section defines what we defend, what we trust, and what is out of scope so security researchers and automated audits focus on real impact.

### High-Value Assets We Protect
1. **Tenant isolation & customer data:** Financial records, invoices, payroll/bank details, employee PII, and uploaded attachments must never cross workspace boundaries or leak to unauthorized roles.
2. **Payment & infrastructure secrets:** Stripe, Razorpay, Postmark, Cloudflare R2, database credentials, `SECRET_KEY_BASE`, and Active Record encryption keys.
3. **Authentication & session integrity:** Devise sessions, 2FA/TOTP/passkeys, OAuth callbacks, API tokens, and MCP endpoints.
4. **File upload & document processing:** User-uploaded images, receipts, and PDF generation (`libvips`, `imagemagick`, `chromium`/`ferrum`, `poppler`, `qpdf`).

### Trusted Boundaries
- Cloudflare edge/WAF/Tunnel and Hetzner host OS, systemd units, and firewall rules.
- Authenticated super-admin operators managing host infrastructure and environment secrets.
- Ruby runtime, OS packages, and database engine once patched to supported releases.

### Out of Scope
We do not treat the following as application security vulnerabilities:
- Attacks requiring an attacker who already controls environment variables, `Gemfile`, container filesystem, host root, or `SECRET_KEY_BASE`.
- Vulnerabilities in development-only or test-only tooling not shipped in production images.
- Missing rate limits or theoretical DoS without a reproducible impact beyond existing `Rack::Attack` and Cloudflare WAF protections.
- Claims without a concrete reproduction or realistic attack path against a supported version.

## Reporting a Security Vulnerability

If you discover a security vulnerability in Miru Web, please report it privately:

1. **Privately Notify the Maintainers:** Email [security@saeloun.com](mailto:security@saeloun.com) (or [hello@saeloun.com](mailto:hello@saeloun.com)). Do not disclose the issue publicly until it has been resolved.
2. **Provide Details:**
   - Clear description of the vulnerability and affected component/route.
   - Step-by-step reproduction or minimal proof of concept.
   - Affected commit/release version and impact assessment.
3. **Keep Communication Confidential:** Do not publish exploit details until maintainers confirm a fix is deployed.

## Vulnerability Handling Process

1. **Triage:** Acknowledge within 24 hours and verify reproducibility against our threat model.
2. **Patch & Verification:** Develop a fix with regression tests and verify via CI security checks (`bundle-audit`, `pnpm audit`, Brakeman).
3. **Release & Disclosure:** Deploy to production, publish the fix, and coordinate responsible disclosure.

## Supported Versions

Security fixes are applied to the active `develop` and `production` branches. Older releases are not backported; self-hosted deployments should track the published `production` container image tag (built from the `production` branch) or `latest` (built from `develop`).
