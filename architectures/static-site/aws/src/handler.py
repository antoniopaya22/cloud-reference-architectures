"""Contact form behind CloudFront (Lambda function URL with Origin Access Control, payload format 2.0).

GET  /api/challenge  → a signed proof-of-work challenge for the form widget
POST /api/contact    → validates, checks the solved challenge and stores the submission in S3

The HMAC key is read once per execution environment from Secrets Manager with the function's own role;
it is never an environment variable and never reaches the browser.
"""

import base64
import json
import os

import boto3
from botocore.exceptions import ClientError

import form

S3 = boto3.client("s3")
SECRETS = boto3.client("secretsmanager")
BUCKET = os.environ["SUBMISSIONS_BUCKET"]
SECRET_ARN = os.environ["HMAC_SECRET_ARN"]
MAX_NUMBER = int(os.environ.get("CHALLENGE_MAX_NUMBER", "100000"))
ALLOWED_ORIGINS = {o for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o}
_key: bytes | None = None


def _hmac_key() -> bytes:
    global _key
    if _key is None:
        _key = SECRETS.get_secret_value(SecretId=SECRET_ARN)["SecretString"].encode()
    return _key


def _response(status: int, body: object) -> dict:
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json", "cache-control": "no-store"},
        "body": json.dumps(body),
    }


def _log(message: str, **fields: object) -> None:
    print(json.dumps({"message": message, **fields}), flush=True)


def handler(event: dict, _context: object) -> dict:
    method = event.get("requestContext", {}).get("http", {}).get("method", "")
    path = event.get("rawPath", "").rstrip("/")
    headers = event.get("headers") or {}

    if path == "/api/challenge" and method == "GET":
        return _response(200, form.new_challenge(_hmac_key(), MAX_NUMBER))

    if path != "/api/contact":
        return _response(404, {"error": "not found"})
    if method != "POST":
        return _response(405, {"error": "use POST"})
    if ALLOWED_ORIGINS and headers.get("origin") not in ALLOWED_ORIGINS:
        return _response(403, {"error": "origin not allowed"})

    body = event.get("body") or ""
    if event.get("isBase64Encoded"):
        body = base64.b64decode(body)
    try:
        result = form.submission(_hmac_key(), body, headers.get("content-type"))
        if result is None:
            _log("honeypot filled, dropped")
            return _response(202, {"ok": True})
        name, fields = result
        S3.put_object(
            Bucket=BUCKET,
            Key=f"submissions/{name}",
            Body=form.record(fields, headers.get("user-agent")),
            ContentType="application/json",
            IfNoneMatch="*",  # create-only: a replayed challenge maps to an existing object
        )
    except form.Rejected as rejected:
        return _response(rejected.status, {"error": rejected.message})
    except ClientError as error:
        if error.response["Error"]["Code"] in ("PreconditionFailed", "ConditionalRequestConflict"):
            return _response(409, {"error": "this form was already sent"})
        raise
    _log("submission stored", object=name)
    return _response(202, {"ok": True})
