# Serverless API on Azure

API Management (Consumption) → Azure Functions (Flex Consumption, Python) → Cosmos DB for NoSQL (serverless),
with no keys anywhere: every hop authenticates with a managed identity and Entra ID. One customer-managed key in
Key Vault encrypts the database and the function's storage.

```
client ──HTTPS + subscription key──▶ API Management ──Entra ID token──▶ Function App "api" ──RBAC──▶ Cosmos DB "items"
                                      │ rate limit per key               │ own identity, max instances   │ serverless, PITR, CMK
                                      └──────────────▶ Application Insights ◀──────────────┘
                                                        (Log Analytics, Entra ID ingestion only)
```

## What gets created

| File | Resources |
|---|---|
| `stack/api.tf` | API Management (Consumption) with its identity, the items API with three operations, rate-limit policy, product, backend, Application Insights logger and diagnostic (W3C correlation) |
| `stack/function.tf` | Flex Consumption plan and Function App (Python 3.13) with App Service authentication, its storage account (CMK, no shared keys) and package container, the Entra ID application that is the token audience |
| `stack/data.tf` | Cosmos DB account (serverless, local auth disabled, continuous backup, CMK), `items` database and container, optional `CanNotDelete` lock |
| `stack/identity.tf` | Identities for the function and the gateway; Cosmos DB custom data role (`read`, `create`, `executeQuery`) on the container only; storage and telemetry roles |
| `stack/keyvault.tf` | Premium Key Vault (RBAC, purge protection), HSM key with yearly rotation, the encryption identity Cosmos DB and Storage use |
| `stack/monitoring.tf` | Log Analytics workspace, workspace-based Application Insights (Entra ID ingestion only), diagnostic settings for Cosmos DB, Key Vault, the function and its blobs |
| `src/` | Function code (Python v2 programming model): `GET /items`, `POST /items`, `GET /items/{id}` |

## Choices

- **No keys, end to end.** Cosmos DB has local (key) auth disabled and the function uses a data-plane role that
  allows only what the code does, on one container. The function's storage account has shared keys disabled.
  Application Insights accepts only Entra ID authenticated telemetry. API Management calls the function with a
  token from its own managed identity, and App Service authentication rejects anything else, so the function's
  public hostname is useless without that identity.
- **Subscription keys on the API.** In the Consumption tier `rate-limit` counts per subscription and
  `rate-limit-by-key` is not available, so the API requires a key to make throttling work. Keys are created
  outside Terraform (see Deploy) so they never reach the state. They identify callers; they are not
  authentication: add `validate-jwt` with your OIDC provider before real data.
- **Maximum instance count as the fuse.** `function_max_instances × function_http_concurrency` is the hard ceiling
  on concurrent requests, whatever the rate limit says. It protects Cosmos DB, the bill and downstream services.
- **Flex Consumption.** Scales to zero, per-instance memory sizes, managed identity for the deployment storage, and
  VNet integration when you need it. Code is published separately (Functions Core Tools or CI) so the platform
  builds the Python dependencies; Terraform owns the infrastructure.
- **Serverless Cosmos DB.** Pay per request unit and storage, nothing when idle. Move to provisioned autoscale
  throughput when traffic is steady and you have measured the saving.
- **Customer-managed key where it is cheap.** Cosmos DB and the function storage use the stack key through their
  own identity. Log Analytics stays on Microsoft-managed keys: workspace CMK needs a dedicated cluster with a
  100 GB/day commitment.
- **No VNet.** API Management Consumption cannot join one, so the function and its dependencies keep public
  endpoints protected by Entra ID. With a VNet, move to API Management Standard v2 or Premium, add VNet
  integration to the function and private endpoints to Cosmos DB, Storage and Key Vault.

## What drives the cost

API Management calls (the first million per month are free), function execution time × instance memory,
Cosmos DB request units and storage, Log Analytics ingestion, and a fixed monthly fee for the HSM key. With no
traffic the stack costs little more than the key and a few cents of storage.

## Deploy

Prerequisites: Terraform ≥ 1.11, Azure CLI, Azure Functions Core Tools v4, and an identity that can apply it
(your own, or the CI identity from `architectures/iam-keyless-ci/azure`) with:

- `Contributor` and `Role Based Access Control Administrator` (the stack creates role assignments for its own
  identities) on the subscription;
- `Key Vault Crypto Officer` on the subscription, to create the key (management-plane roles do not include it);
- Microsoft Graph `Application.ReadWrite.OwnedBy`, to create the Entra ID application of the API.

```bash
cd environments/dev
cp terraform.tfvars.example terraform.tfvars   # set subscription_id
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Role assignments take a few minutes to propagate. If the first apply fails creating Cosmos DB or the storage
account with a Key Vault access error, run `terraform apply` again.

Publish the code (remote build on the platform), then create a subscription key for yourself:

```bash
FN=$(terraform output -raw function_app_name)
(cd ../../src && func azure functionapp publish "$FN" --python)

APIM_ID=$(terraform output -raw api_management_id)
az rest --method put --url "https://management.azure.com${APIM_ID}/subscriptions/dev-client?api-version=2022-08-01" \
  --body "{\"properties\":{\"scope\":\"${APIM_ID}/products/$(terraform output -raw product_id)\",\"displayName\":\"dev client\",\"state\":\"active\"}}"
KEY=$(az rest --method post --url "https://management.azure.com${APIM_ID}/subscriptions/dev-client/listSecrets?api-version=2022-08-01" --query primaryKey -o tsv)

curl -s -X POST "$(terraform output -raw api_url)/items" -H "Ocp-Apim-Subscription-Key: $KEY" -H 'content-type: application/json' -d '{"name":"first"}'
curl -s "$(terraform output -raw api_url)/items" -H "Ocp-Apim-Subscription-Key: $KEY"
```

`prod` differs only in sizes and protections: bigger instances and more of them, a higher rate limit, 365-day
log retention, 30-day point-in-time restore, zone-redundant storage and a delete lock on the Cosmos DB account.

Set `key_vault_allowed_ip_ranges` to close the Key Vault firewall to everything but your runners' egress
addresses; Terraform reads the key on every plan.

## Checks

```bash
../../../scripts/check.sh architectures/serverless-api/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with mocked `azurerm` and `azuread` providers: names (including the 24-character
limits), serverless and key-less Cosmos DB, continuous backup, the instance cap, identity-based storage, required
authentication, subscription-scoped rate limiting, W3C correlation, key rotation, the production lock and input
validation are verified without a subscription.
