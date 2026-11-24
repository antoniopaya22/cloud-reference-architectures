# Conventions

Every stack in this repository follows the rules below. They come from running these patterns in production;
when a stack breaks one, its README says why.

## Layout of a case

```
architectures/<case>/
├── README.md                  problem, diagram, decisions, what drives the cost, status per platform
├── aws/ | azure/ | gcp/
│   ├── README.md              how this platform solves the case, prerequisites, how to deploy
│   ├── stack/                 the case as one module (topic files: network.tf, api.tf, data.tf, iam.tf …)
│   │   └── tests/*.tftest.hcl terraform test with mock providers: runs offline, no cloud account
│   ├── environments/
│   │   ├── dev/               backend.tf · versions.tf · main.tf · variables.tf · outputs.tf · terraform.tfvars.example
│   │   └── prod/              same files; environments only change sizes and protections
│   └── src/                   minimal application code the stack deploys, when it needs any
└── onprem/                    docker compose for a single host and/or Kubernetes manifests / Helm values
```

- **One root per environment.** `environments/<env>/main.tf` calls `../../stack` and sets sizes. No workspaces:
  separate roots give separate state, separate plans and separate permissions.
- **`stack/` is the unit of reuse.** Copy the whole `<platform>/` folder into your repository and you have a working
  starting point. Shared building blocks used by several cases live in `modules/<platform>/`.
- **No community modules.** Every resource is visible in the repository so it can be read, reviewed and changed.

## Bootstrap and app are different stacks

The identity that deploys a stack must not be able to widen its own permissions.

- `architectures/iam-keyless-ci/<platform>/` creates the state storage and the CI identities: one **read-only
  identity for `plan`** on pull requests and one **identity for `apply`** limited to the protected branch.
  A person applies it once with their own credentials.
- Application stacks are applied by CI with those identities. They never create or modify the CI identities.

## State

| Platform | Backend | Locking |
|---|---|---|
| AWS | S3, versioned, encrypted, public access blocked | `use_lockfile = true` (native S3 lock, no DynamoDB) |
| Azure | Storage account blob container, Entra ID auth (`use_azuread_auth = true`) | blob lease |
| GCP | GCS bucket, versioned, uniform access | built-in |

One state key per stack and environment: `<project>/<case>/<env>.tfstate`. Backend values are left as
placeholders in `backend.tf` and filled with `-backend-config` or edited after copying.

## Versions

- `required_version = ">= 1.11"` (ephemeral resources and write-only arguments).
- Providers pinned with `~>` to a minor version; `.terraform.lock.hcl` is committed in every environment root.

## Names and tags

- Names: `<project>-<env>-<piece>` (e.g. `acme-dev-api`). Where a platform limits characters or length
  (storage accounts, buckets), the stack derives a compliant name from the same parts.
- Tags / labels on every resource, set once at the provider (`default_tags` on AWS, a `tags` local on Azure,
  `default_labels` on GCP):

| Key | Value |
|---|---|
| `project` | the project name |
| `environment` | `dev`, `prod` … |
| `managed-by` | `terraform` |
| `repository` | where the code lives |
| `case` | the architecture case (`serverless-api`, `web-app` …) |

## Secrets

- No secret is ever a variable default, a committed tfvars value or an output.
- Generated secrets use `ephemeral` resources and **write-only arguments** (`secret_string_wo`, `password_wo` …)
  so they never reach the state file.
- Applications read secrets at runtime from the platform secret store through their own identity.

## Identity

- No static keys anywhere: CI uses OIDC federation (GitHub Actions → AWS IAM role / Entra ID federated credential /
  GCP Workload Identity Federation), restricted to the repository and, where the platform allows it, to the
  workflow file: `job_workflow_ref` conditions on AWS, attribute conditions on GCP. Azure federated credentials
  only match the subject exactly, so branch and workflow restrictions come from GitHub environment protection rules.
- On AWS, application stacks accept `permissions_boundary_arn` and attach it to every role they create, so the
  CI deploy role (which must set that boundary) can never create a role more powerful than itself.
- Every runtime component gets its own identity with only the permissions it uses. Task role ≠ execution role.

## Network defaults

- Nothing public except the entry point (CDN, API gateway or load balancer).
- Databases and caches in private subnets; private endpoints / VPC endpoints for platform services where available.
- TLS everywhere; minimum TLS 1.2, 1.3 where the service allows choosing.

## Quality gates (CI)

Only the stacks touched by a change are checked:

1. `terraform fmt -check -recursive`
2. `terraform init -backend=false` + `terraform validate` in every environment root
3. `terraform test` in every `stack/` (mock providers, no credentials)
4. `tflint` with the platform ruleset
5. `checkov` (findings that are accepted carry an inline `checkov:skip` with the reason)
6. `gitleaks` on every push

## Status labels

| Label | Meaning |
|---|---|
| `validated` | passes every gate above; not deployed by this repository's CI |
| `deployed` | additionally applied end to end against a real account |
| `docs` | design and folder structure only, Terraform pending |
