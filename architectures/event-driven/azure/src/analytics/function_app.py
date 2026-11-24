"""Analytics consumer: lands every event, raw, in the lake (ADLS Gen2), one blob per event.

Dedup key: the envelope "id" is the blob name, so a redelivered event overwrites itself. The path
<type>/v<version>/dt=<date>/ keeps schema versions apart and lets Fabric or Spark prune by date.
"""

import json
import os

import azure.functions as func
from azure.identity import ManagedIdentityCredential
from azure.storage.blob import ContainerClient

app = func.FunctionApp()

lake = ContainerClient(
    account_url=os.environ["LAKE_ENDPOINT"],
    container_name=os.environ["LAKE_CONTAINER"],
    credential=ManagedIdentityCredential(client_id=os.environ["AZURE_CLIENT_ID"]),
)


@app.service_bus_topic_trigger(arg_name="msg", topic_name="%TOPIC_NAME%",
                               subscription_name="%SUBSCRIPTION_NAME%", connection="ServiceBusConnection")
def analytics(msg: func.ServiceBusMessage) -> None:
    body = msg.get_body()
    event = json.loads(body)
    path = f"{event['type']}/v{event['version']}/dt={event['occurred_at'][:10]}/{event['id']}.json"
    lake.upload_blob(path, body, overwrite=True)
