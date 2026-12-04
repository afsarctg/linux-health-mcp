"""Log text is UNTRUSTED: anyone who can write to a log can write words aimed at the agent reading it.

We never put raw log text in a finding's summary/evidence. Excerpts go in a separate, clearly labelled field,
with control characters stripped, length capped and secret-shaped tokens redacted.
"""

import re
import unicodedata

_IDENT = re.compile(r"[^A-Za-z0-9_.@-]")
# ALLOWLIST: visible letters, digits, punctuation, symbols and the plain space only. Everything else (controls, bidi/
# zero-width/TAG format chars, combining marks incl. variation selectors, private use, unassigned, line/para separators,
# non-standard spaces) becomes a space. Plus visible-category characters that render blank:
_KEEP_PREFIXES = ("L", "N", "P", "S")
_MARKS = ("Mn", "Mc")  # combining marks: needed for Bengali/Devanagari etc.; kept only after a letter, max 3 in a row
_VARIATION = re.compile("[\ufe00-\ufe0f\U000e0100-\U000e01ef]")
_BLANK_LOOKALIKES = {"\u115f", "\u1160", "\u3164", "\uffa0", "\u2800", "\u2062", "\u2063", "\u2064"}
# Secret KEY names are matched anywhere inside an identifier (db_password, MYSQL_PWD, api_token, secret_key...).
# This is still pattern matching (a denylist of key shapes): best effort, documented as such.
_KEYWORDS = r"pass(?:word|wd|phrase)?|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|credential|auth|cookie|session"
_SECRETS = [
    # <ident containing a keyword> = / : value  -> redact the WHOLE rest of the line (no quote parsing to get wrong)
    (re.compile(r"""(?i)(["']?[\w.-]*(?:""" + _KEYWORDS + r""")[\w.-]*["']?\s*[=:]\s*).*$"""), r"\1[REDACTED]"),
    # keyword followed by whitespace then a value: "password hunter2"
    (re.compile(r"(?i)\b(pass(?:word|wd|phrase)?|pwd|secret|token)\s+\S.*$"), r"\1 [REDACTED]"),
    # mysql-style -p<secret> / --password <secret>
    (re.compile(r"(?<![\w-])(-p)(?=\S)\S+"), r"\1[REDACTED]"),
    (re.compile(r"(?i)\b(authorization|bearer|cookie|set-cookie)\b.*$"), r"\1 [REDACTED]"),
    (re.compile(r"\b(AKIA|ASIA)[A-Z0-9]{16}\b"), "[REDACTED_AWS_KEY]"),
    (re.compile(r"://[^/\s:@]+:[^/\s@]+@"), "://[REDACTED]@"),
    (re.compile(r"\b[A-Za-z0-9+/_-]{32,}={0,2}"), "[REDACTED_LONG_TOKEN]"),
    (re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b"), "[REDACTED_EMAIL]"),
]


def safe_identifier(s: str) -> str:
    return _IDENT.sub("_", s)[:64] or "_"


# Host-supplied names are attacker-influenced (any local user can log under any tag; FUSE mounts can be named freely).
# Pattern checks on them kept failing review, so: they NEVER appear in trusted fields. Findings use stable placeholders;
# real names (sanitised) go only into fields labelled untrusted. Exception: a fixed list of standard mount points.
STANDARD_MOUNTS = frozenset({"/", "/boot", "/boot/efi", "/home", "/var", "/var/log", "/var/lib", "/tmp", "/usr",
                             "/opt", "/srv", "/data", "/mnt", "/root"})


def display_mount(path: str) -> str | None:
    return path if path in STANDARD_MOUNTS else None


def _strip_invisible(s: str) -> str:
    s = _VARIATION.sub(" ", unicodedata.normalize("NFKC", s))
    out, marks, prev_letter = [], 0, False
    for ch in s:
        cat = unicodedata.category(ch)
        if ch in _BLANK_LOOKALIKES:
            ch, cat = " ", "Zs"
        if cat in _MARKS:
            if prev_letter and marks < 3:
                out.append(ch)
                marks += 1
            continue
        keep = ch == " " or cat.startswith(_KEEP_PREFIXES)
        out.append(ch if keep else " ")
        prev_letter, marks = keep and cat.startswith("L"), 0
    return "".join(out)


def safe_name(s: str, limit: int = 120) -> str:
    """For host-supplied NAMES (mount points, log tags) shown in untrusted fields: same filtering and key=value
    redaction, but no long-token rule (it would erase ordinary paths)."""
    return safe_excerpt(s, limit, long_tokens=False)


def safe_excerpt(s: str, limit: int = 160, long_tokens: bool = True) -> str:
    """Strip invisible/control characters, redact the WHOLE line, then truncate (never truncate first)."""
    s = _strip_invisible(s)
    for pat, repl in _SECRETS:
        if not long_tokens and repl == "[REDACTED_LONG_TOKEN]":
            continue
        s = pat.sub(repl, s)
    if len(s) > limit:
        cut = s[:limit]
        # do not end on a partial token that could be the start of a secret
        cut = cut.rsplit(" ", 1)[0] if " " in cut else ""
        s = cut + " [...]"
    return s
