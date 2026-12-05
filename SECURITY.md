# Security policy

This server is read-only by design: a fixed allowlist of diagnostic commands, no shell, no writes, and
log text treated as untrusted data (see README).

## Reporting a vulnerability
Please use GitHub's **private vulnerability reporting** ("Security" tab -> "Report a vulnerability").
Do not open a public issue for security problems. You can expect an acknowledgement within 7 days.

## Scope
Allowlist bypass, command or argument injection, secret leakage through tool output, and prompt-injection
paths from log content into agent-facing fields are all in scope.
