"""Log text is UNTRUSTED: anyone who can write to a log can write words aimed at the agent reading it.

We never put raw log text in a finding's summary/evidence. Excerpts go in a separate, clearly labelled field,
with control characters stripped, length capped and secret-shaped tokens redacted.
"""

import re

_IDENT = re.compile(r"[^A-Za-z0-9_.@-]")
_CTRL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f​-‏‪-‮⁦-⁩]")
_SECRETS = [
    (re.compile(r"(?i)\b(password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key)\s*[=:]\s*\S+"), r"\1=[REDACTED]"),
    (re.compile(r"(?i)\b(authorization|bearer)\s*[:=]?\s*\S+(\s+\S+)?"), r"\1 [REDACTED]"),
    (re.compile(r"\b(AKIA|ASIA)[A-Z0-9]{16}\b"), "[REDACTED_AWS_KEY]"),
    (re.compile(r"://[^/\s:@]+:[^/\s@]+@"), "://[REDACTED]@"),
    (re.compile(r"\b[A-Za-z0-9+/_-]{32,}={0,2}\b"), "[REDACTED_LONG_TOKEN]"),
    (re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b"), "[REDACTED_EMAIL]"),
]


def safe_identifier(s: str) -> str:
    return _IDENT.sub("_", s)[:64] or "_"


def safe_excerpt(s: str, limit: int = 160) -> str:
    s = _CTRL.sub(" ", s)
    for pat, repl in _SECRETS:
        s = pat.sub(repl, s)
    return s[:limit]
