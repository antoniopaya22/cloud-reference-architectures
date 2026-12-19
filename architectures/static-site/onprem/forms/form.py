"""Contact form logic shared by every platform: bot challenge, validation and the stored record.

The bot check is a proof-of-work challenge in the ALTCHA format (https://altcha.org): the server signs a
challenge with an HMAC key, the browser finds the number that solves it, and the server verifies the
signature and the solution without keeping any state. The HMAC key is the only secret; it is read at
runtime from the platform's secret store and never reaches the browser.
"""

import base64
import hashlib
import hmac
import json
import re
import secrets
import time

MAX_BODY_BYTES = 16 * 1024
CHALLENGE_TTL_SECONDS = 600
EMAIL = re.compile(r"^[^@\s<>]{1,64}@[A-Za-z0-9.-]{1,252}\.[A-Za-z]{2,24}$")
LIMITS = {"name": 100, "email": 254, "message": 5000}
HONEYPOT = "website"  # hidden field: people leave it empty, naive bots fill it in


class Rejected(Exception):
    """A request the form refuses; carries the HTTP status and a message safe to show."""

    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _sign(key: bytes, text: str) -> str:
    return hmac.new(key, text.encode(), hashlib.sha256).hexdigest()


def new_challenge(key: bytes, max_number: int) -> dict:
    """A signed challenge for the browser widget; expires after CHALLENGE_TTL_SECONDS."""
    salt = f"{secrets.token_hex(12)}?expires={int(time.time()) + CHALLENGE_TTL_SECONDS}"
    number = secrets.randbelow(max_number + 1)
    challenge = hashlib.sha256(f"{salt}{number}".encode()).hexdigest()
    return {
        "algorithm": "SHA-256",
        "challenge": challenge,
        "maxnumber": max_number,
        "salt": salt,
        "signature": _sign(key, challenge),
    }


def verify_solution(key: bytes, payload: object) -> str:
    """Checks a solved challenge (base64 JSON, as the widget sends it). Returns its signature."""
    try:
        solution = json.loads(base64.b64decode(str(payload), validate=True))
        salt, challenge = str(solution["salt"]), str(solution["challenge"])
        number, signature = int(solution["number"]), str(solution["signature"])
        algorithm = solution["algorithm"]
    except (ValueError, KeyError, TypeError):
        raise Rejected(403, "bot check failed") from None

    expires = re.search(r"[?&]expires=(\d+)", salt)
    if algorithm != "SHA-256" or not expires or int(expires.group(1)) < time.time():
        raise Rejected(403, "bot check expired, reload the form")
    if not hmac.compare_digest(_sign(key, challenge), signature):
        raise Rejected(403, "bot check failed")
    if not hmac.compare_digest(hashlib.sha256(f"{salt}{number}".encode()).hexdigest(), challenge):
        raise Rejected(403, "bot check failed")
    return signature


def parse_body(body: bytes | str | None, content_type: str | None) -> dict:
    if not (content_type or "").lower().startswith("application/json"):
        raise Rejected(415, "send the form as application/json")
    raw = body.encode() if isinstance(body, str) else (body or b"")
    if len(raw) > MAX_BODY_BYTES:
        raise Rejected(413, "form too large")
    try:
        data = json.loads(raw)
    except ValueError:
        raise Rejected(400, "body must be JSON") from None
    if not isinstance(data, dict):
        raise Rejected(400, "body must be a JSON object")
    return data


def is_spam(data: dict) -> bool:
    return bool(str(data.get(HONEYPOT) or "").strip())


def validate(data: dict) -> dict:
    """Server-side validation: never trust what the browser checked."""
    fields, errors = {}, {}
    for name, limit in LIMITS.items():
        value = data.get(name)
        value = value.strip() if isinstance(value, str) else ""
        if not value:
            errors[name] = "required"
        elif len(value) > limit:
            errors[name] = f"at most {limit} characters"
        fields[name] = value
    if "email" not in errors and not EMAIL.match(fields["email"]):
        errors["email"] = "not a valid address"
    if errors:
        raise Rejected(400, json.dumps(errors))
    return fields


def record(fields: dict, user_agent: str | None) -> bytes:
    """Body of the stored submission: one small JSON document."""
    return json.dumps(
        {
            "received_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            **fields,
            "user_agent": (user_agent or "")[:300],
        },
        ensure_ascii=False,
    ).encode()


def submission(key: bytes, body: bytes | str | None, content_type: str | None) -> tuple[str, dict] | None:
    """Full check of one POST. Returns the object name and the clean fields, or None for spam that must
    be answered as if it had worked. The object name is derived from the challenge signature, so the
    store's create-only write refuses a replayed challenge."""
    data = parse_body(body, content_type)
    if is_spam(data):
        return None
    signature = verify_solution(key, data.get("altcha"))
    fields = validate(data)
    return f"{hashlib.sha256(signature.encode()).hexdigest()}.json", fields
