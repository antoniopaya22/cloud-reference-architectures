# Serverless API on premises

Knative Serving → a small FastAPI container → PostgreSQL run by CloudNativePG, on any conformant Kubernetes
cluster. The same container runs on one host with `docker compose`.

```
client ──HTTP(S)──▶ ingress (Kourier) ──▶ activator / queue-proxy ──▶ items-api pods ──TLS verify-full──▶ items-db (CNPG)
                                           │ scale to zero, max-scale     │ no SA token, non-root    │ primary + replicas
                                           └─ request logs, traces        └─ JSON logs, OTel         └─ NetworkPolicy
```

## What gets created

| File | Resources |
|---|---|
| `app/` | FastAPI app (`GET /items`, `POST /items`, `GET /items/{id}`, `/healthz`) and its Dockerfile (non-root, OpenTelemetry auto-instrumentation, off until configured) |
| `k8s/knative-service.yaml` | ServiceAccount without a token; Knative Service with scale-to-zero and max-scale annotations, hard `containerConcurrency`, restricted security context, database settings from the CNPG secret, the CA mounted for `verify-full` |
| `k8s/postgres.yaml` | CloudNativePG `Cluster`: three instances with anti-affinity, `items` database owned by an `app` role, no superuser access, TLS 1.3 minimum |
| `k8s/networkpolicy.yaml` | Only the API pods, the other instances and the CNPG operator reach PostgreSQL |
| `k8s/namespace.yaml` | `items` namespace with Pod Security `baseline` enforced and `restricted` reported |
| `k8s/secret.example.yaml` | The shape of a bring-your-own database credential, with a placeholder; not applied |
| `k8s/kustomization.yaml` | Applies the above into the `items` namespace and sets the image tag |
| `docker-compose.yml` | The API and PostgreSQL 17 on one host, password from a git-ignored `.env` |

## Choices

- **Knative for the serverless part.** Scale to zero, request-driven autoscaling and revisions, on infrastructure
  you already run. `max-scale × containerConcurrency` (10 × 20) is the hard ceiling on concurrent requests;
  the activator buffers the excess instead of overloading the database. Per-client rate limits belong to the
  ingress layer (Envoy local rate limits with Contour or Istio, or your API gateway).
- **CloudNativePG instead of a hand-written StatefulSet.** It handles failover, replicas, TLS certificates,
  rolling updates and backups, and it generates the application password into a secret. Nothing secret is in this
  repository: the API reads `items-db-app`; `secret.example.yaml` shows the shape for teams that inject their own
  password from a secret manager.
- **Connection budget.** max-scale (10) × pool size per pod (5) = 50 connections, well under `max_connections` (100).
  Raise them together.
- **Least privilege.** The API pods have no Kubernetes API token and run non-root with a read-only filesystem.
  The database role owns only the `items` database; superuser access is disabled. The NetworkPolicy needs a CNI that
  enforces it (Calico, Cilium …).
- **Encryption.** Traffic between the API and PostgreSQL is TLS with certificate and hostname verification
  against the CA CNPG generates (only `ca.crt` is mounted). Encryption at rest is a cluster concern, not a
  manifest one: use a StorageClass that encrypts volumes (LUKS through your CSI driver, Ceph RBD encryption …) and
  configure Kubernetes Secret encryption with a KMS v2 provider backed by your HSM or Vault. That is this
  platform's customer-managed key.
- **Logs and traces.** The app logs JSON to stdout for your log pipeline (Fluent Bit, Vector, Loki …). Turn on
  Knative request logs and request tracing in the `config-observability` ConfigMap (`config-tracing` on older
  releases), and set `OTEL_TRACES_EXPORTER=otlp` and `OTEL_EXPORTER_OTLP_ENDPOINT` on the service to get spans
  from the app and its SQL calls, correlated through W3C trace context.
- **Public on purpose.** Like the AWS sample, the API has no authentication. Put an authenticating proxy or the
  ingress' JWT validation in front before real data, and serve it over TLS (Knative's cert-manager integration).

## What drives the cost

Cluster capacity. The API pods disappear when idle; PostgreSQL does not: three instances, their memory and their
volumes are the fixed cost. Use `instances: 1` for a lab cluster.

## Deploy

Prerequisites: Kubernetes ≥ 1.30 with a default StorageClass and a CNI that enforces NetworkPolicy, `kubectl`,
a container registry the cluster can pull from.

**Knative Serving** with the Kourier networking layer ([releases](https://github.com/knative/serving/releases)):

```bash
KNATIVE=v1.x.y   # latest knative-serving release
kubectl apply -f https://github.com/knative/serving/releases/download/knative-$KNATIVE/serving-crds.yaml
kubectl apply -f https://github.com/knative/serving/releases/download/knative-$KNATIVE/serving-core.yaml
kubectl apply -f https://github.com/knative/net-kourier/releases/download/knative-$KNATIVE/kourier.yaml
kubectl patch configmap/config-network -n knative-serving --type merge \
  -p '{"data":{"ingress-class":"kourier.ingress.networking.knative.dev"}}'
# lab DNS (sslip.io); for real use, set your domain in config-domain
kubectl apply -f https://github.com/knative/serving/releases/download/knative-$KNATIVE/serving-default-domain.yaml
```

**CloudNativePG operator** ([releases](https://github.com/cloudnative-pg/cloudnative-pg/releases)):

```bash
CNPG=1.x.y   # latest operator release
kubectl apply --server-side -f \
  https://raw.githubusercontent.com/cloudnative-pg/cloudnative-pg/release-${CNPG%.*}/releases/cnpg-$CNPG.yaml
kubectl rollout status deployment -n cnpg-system cnpg-controller-manager
```

**The API:**

```bash
docker build -t registry.example.com/acme/items-api:0.1.0 app
docker push registry.example.com/acme/items-api:0.1.0

kubectl apply -k k8s
kubectl wait --for=condition=Ready cluster/items-db -n items --timeout=10m
kubectl get ksvc items-api -n items          # URL column

URL=$(kubectl get ksvc items-api -n items -o jsonpath='{.status.url}')
curl -s -X POST "$URL/items" -H 'content-type: application/json' -d '{"name":"first"}'
curl -s "$URL/items"
```

Change the image name and tag in `k8s/kustomization.yaml` (`images:`) for your registry. Before real data, add
backups: the Barman Cloud plugin for CloudNativePG with an S3-compatible object store gives base backups, WAL
archiving and point-in-time recovery.

**One host, without Kubernetes:**

```bash
cp .env.example .env          # set POSTGRES_PASSWORD
docker compose up --build -d
curl -s -X POST http://localhost:8080/items -H 'content-type: application/json' -d '{"name":"first"}'
curl -s http://localhost:8080/items
```

## Checks

```bash
python3 -c "import yaml,sys;[list(yaml.safe_load_all(open(f))) for f in sys.argv[1:]]" k8s/*.yaml docker-compose.yml
kubectl kustomize k8s > /dev/null
POSTGRES_PASSWORD=check docker compose config -q
```

There is no Terraform here, so `scripts/check.sh` does not apply. The API answers like the cloud versions:
`201` with the new item, `400 {"error": …}` for a bad body, `404 {"error": "not found"}` for an unknown id.
