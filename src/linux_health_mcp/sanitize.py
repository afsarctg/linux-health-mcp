"""Log text is UNTRUSTED: anyone who can write to a log can write words aimed at the agent reading it.

We never put raw log text in a finding's summary/evidence. Excerpts go in a separate, clearly labelled field,
with control characters stripped, length capped and secret-shaped tokens redacted.
"""

import re
import unicodedata

_IDENT = re.compile(r"[^A-Za-z0-9_.@-]")
_CTRL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f​-‏‪-‮⁦-⁩]")
# ALLOWLIST: visible letters, digits, punctuation, symbols and the plain space only. Everything else (controls, bidi/
# zero-width/TAG format chars, combining marks incl. variation selectors, private use, unassigned, line/para separators,
# non-standard spaces) becomes a space. Plus visible-category characters that render blank:
_KEEP_PREFIXES = ("L", "N", "P", "S")
_BLANK_LOOKALIKES = {"\u115f", "\u1160", "\u3164", "\uffa0", "\u2800", "\u2062", "\u2063", "\u2064"}
_KEYS = r"password|passwd|pwd|secret|token|api[_-]?key|access[_-]?key|client[_-]?secret|private[_-]?key"
_SECRETS = [
    # key=value / key: value / "key": "value" / 'key'='value with spaces'
    # after a secret key, redact the WHOLE rest of the line: no quote/escape parsing to get wrong.
    (re.compile(r"""(?i)(["']?\b(?:""" + _KEYS + r""")\b["']?\s*[=:]\s*).*$"""), r"\1[REDACTED]"),
    (re.compile(r"(?i)\b(authorization|bearer)\b.*$"), r"\1 [REDACTED]"),
    (re.compile(r"\b(AKIA|ASIA)[A-Z0-9]{16}\b"), "[REDACTED_AWS_KEY]"),
    (re.compile(r"://[^/\s:@]+:[^/\s@]+@"), "://[REDACTED]@"),
    (re.compile(r"\b[A-Za-z0-9+/_-]{32,}={0,2}"), "[REDACTED_LONG_TOKEN]"),
    (re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b"), "[REDACTED_EMAIL]"),
]


def safe_identifier(s: str) -> str:
    return _IDENT.sub("_", s)[:64] or "_"


def _strip_invisible(s: str) -> str:
    s = unicodedata.normalize("NFKC", s)
    return "".join(
        ch if (ch == " " or unicodedata.category(ch).startswith(_KEEP_PREFIXES)) and ch not in _BLANK_LOOKALIKES else " "
        for ch in s
    )


def safe_excerpt(s: str, limit: int = 160) -> str:
    """Strip invisible/control characters, redact the WHOLE line, then truncate (never truncate first)."""
    s = _strip_invisible(s)
    for pat, repl in _SECRETS:
        s = pat.sub(repl, s)
    if len(s) > limit:
        cut = s[:limit]
        # do not end on a partial token that could be the start of a secret
        cut = cut.rsplit(" ", 1)[0] if " " in cut else ""
        s = cut + " [...]"
    return s
