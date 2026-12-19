"""Contact form on Cloud Run functions (Python, HTTP trigger) behind the load balancer on /api/*.

GET  /api/challenge  → a signed proof-of-work challenge for the form widget
POST /api/contact    → validates, checks the solved challenge and stores the submission in Cloud Storage

Ingress admits only the load balancer (and the VPC). The HMAC key reaches the process as HMAC_KEY, which the
platform resolves from Secret Manager with the function's service account when an instance starts; it is
never in the function's configuration or in Terraform state. Logs are one JSON object per line on stdout.
"""

import json
import os

import functions_framework
from google.api_core.exceptions import PreconditionFailed
from google.cloud import storage

import form

SUBMISSIONS = storage.Client().bucket(os.environ["SUBMISSIONS_BUCKET"])
KEY = os.environ["HMAC_KEY"].encode()
MAX_NUMBER = int(os.environ.get("CHALLENGE_MAX_NUMBER", "100000"))
ALLOWED_ORIGINS = {o for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o}


def _log(severity: str, message: str, **fields: object) -> None:
    print(json.dumps({"severity": severity, "message": message, **fields}), flush=True)


def _response(status: int, body: object):
    return json.dumps(body), status, {"content-type": "application/json", "cache-control": "no-store"}


@functions_framework.http
def handle(request):
    path = request.path.rstrip("/")

    if path == "/api/challenge" and request.method == "GET":
        return _response(200, form.new_challenge(KEY, MAX_NUMBER))

    if path != "/api/contact":
        return _response(404, {"error": "not found"})
    if request.method != "POST":
        return _response(405, {"error": "use POST"})
    if ALLOWED_ORIGINS and request.headers.get("origin") not in ALLOWED_ORIGINS:
        return _response(403, {"error": "origin not allowed"})

    try:
        result = form.submission(KEY, request.get_data(cache=False), request.headers.get("content-type"))
        if result is None:
            _log("INFO", "honeypot filled, dropped")
            return _response(202, {"ok": True})
        name, fields = result
        # if_generation_match=0: create only; a replayed challenge maps to an existing object.
        SUBMISSIONS.blob(f"submissions/{name}").upload_from_string(
            form.record(fields, request.headers.get("user-agent")),
            content_type="application/json",
            if_generation_match=0,
        )
    except form.Rejected as rejected:
        return _response(rejected.status, {"error": rejected.message})
    except PreconditionFailed:
        return _response(409, {"error": "this form was already sent"})
    _log("INFO", "submission stored", object=name)
    return _response(202, {"ok": True})
