"""Contact form on Azure Functions (Python v2 programming model) behind Front Door, route prefix /api.

GET  /api/challenge  → a signed proof-of-work challenge for the form widget
POST /api/contact    → validates, checks the solved challenge and stores the submission as a blob

Only Front Door reaches this app (access restrictions: AzureFrontDoor.Backend service tag and this
profile's X-Azure-FDID). The HMAC key is read from Key Vault with the app's managed identity at runtime;
the submissions container is written with the same identity. No keys or connection strings anywhere.
"""

import json
import logging
import os

import azure.functions as func
from azure.core.exceptions import ResourceExistsError
from azure.identity import ManagedIdentityCredential
from azure.keyvault.secrets import SecretClient
from azure.storage.blob import BlobServiceClient, ContentSettings

import form

app = func.FunctionApp(http_auth_level=func.AuthLevel.ANONYMOUS)

_credential = ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"])
_secrets = SecretClient(os.environ["KEY_VAULT_URI"], credential=_credential)
SUBMISSIONS = BlobServiceClient(os.environ["SUBMISSIONS_BLOB_ENDPOINT"], credential=_credential).get_container_client(
    os.environ["SUBMISSIONS_CONTAINER"]
)
MAX_NUMBER = int(os.environ.get("CHALLENGE_MAX_NUMBER", "100000"))
ALLOWED_ORIGINS = {o for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o}
_key: bytes | None = None


def _hmac_key() -> bytes:
    global _key
    if _key is None:
        _key = _secrets.get_secret(os.environ["HMAC_SECRET_NAME"]).value.encode()
    return _key


def _response(status: int, body: object) -> func.HttpResponse:
    return func.HttpResponse(
        json.dumps(body), status_code=status, mimetype="application/json", headers={"cache-control": "no-store"}
    )


@app.route(route="challenge", methods=["GET"])
def challenge(req: func.HttpRequest) -> func.HttpResponse:
    return _response(200, form.new_challenge(_hmac_key(), MAX_NUMBER))


@app.route(route="contact", methods=["POST"])
def contact(req: func.HttpRequest) -> func.HttpResponse:
    if ALLOWED_ORIGINS and req.headers.get("origin") not in ALLOWED_ORIGINS:
        return _response(403, {"error": "origin not allowed"})
    try:
        result = form.submission(_hmac_key(), req.get_body(), req.headers.get("content-type"))
        if result is None:
            logging.info("honeypot filled, dropped")
            return _response(202, {"ok": True})
        name, fields = result
        # overwrite=False sends If-None-Match: * — a replayed challenge maps to an existing blob.
        SUBMISSIONS.upload_blob(
            name,
            form.record(fields, req.headers.get("user-agent")),
            overwrite=False,
            content_settings=ContentSettings(content_type="application/json"),
        )
    except form.Rejected as rejected:
        return _response(rejected.status, {"error": rejected.message})
    except ResourceExistsError:
        return _response(409, {"error": "this form was already sent"})
    logging.info("submission stored: %s", name)
    return _response(202, {"ok": True})
