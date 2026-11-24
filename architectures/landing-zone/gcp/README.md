# Landing zone on Google Cloud

Folders under the organization, projects from a map, organization policies, an organization log sink
to a central log bucket, group bindings on folders and a budget per project. One root
(`environments/org`) run from a seed project in the bootstrap folder.

```
organizations/<org_id>     org policies: no SA keys · OS Login · no VM external IPs · uniform bucket access
│                          · public access prevention · resource locations · domain-restricted sharing
│                          audit config (ADMIN_READ, allServices) · sink ──▶ <project>-org-audit (logging project)
├── bootstrap              seed project: Terraform state, CI identity (iam-keyless-ci)
├── common                 logging · network-hub …
├── production             app-prod …
├── non-production         app-nonprod …
└── sandbox                sandbox-team …
```

## What gets created

| File | Resources |
|---|---|
| `stack/folders.tf` | Folders bootstrap, common, production, non-production, sandbox (deletion protection on) |
| `stack/projects.tf` | Projects from `projects`: in their folder, linked to the billing account, no default network, listed APIs enabled |
| `stack/org_policies.tf` | `google_org_policy_policy` at the organization for the seven constraints below |
| `stack/logging.tf` | Log bucket in the logging project (Log Analytics on, retention, optional lock), organization sink with `include_children`, bucket-scoped writer role for the sink identity, organization-wide Data Access audit config |
| `stack/iam.tf` | Group bindings on folders from `folder_iam` |
| `stack/budgets.tf` | Email notification channels and a monthly budget per project: 80 % actual, 100 % forecast |

| Constraint | Rule |
|---|---|
| `iam.disableServiceAccountKeyCreation` | enforced |
| `compute.requireOsLogin` | enforced |
| `compute.vmExternalIpAccess` | deny all |
| `storage.uniformBucketLevelAccess` | enforced |
| `storage.publicAccessPrevention` | enforced |
| `gcp.resourceLocations` | `allowed_locations` (default `in:eu-locations`) |
| `iam.allowedPolicyMemberDomains` | `allowed_customer_ids` (your Cloud Identity / Workspace customer ID) |

## Choices

- **One root, no dev/prod split.** The environments are folders. Stack-owned resources are named
  `<project>-org-…`; projects are `<project>-<key>` unless `project_id` is set (project IDs are global).
- **Organization policies at the top, exceptions below.** Everything is set once at the organization.
  When a folder or project needs an exception (a sandbox VM with an external IP, a partner domain in
  IAM), add a `google_org_policy_policy` with that folder or project as parent instead of weakening the
  organization's.
- **Organization sink to a log bucket, not to BigQuery or GCS.** Log buckets keep the logs queryable in
  Logging and, with Log Analytics on, with SQL, at no extra storage cost. The sink identity may write to
  this bucket only (IAM condition on the bucket name). `lock_log_bucket` makes retention irreversible;
  decide it before auditors rely on it.
- **Admin-read audit logs everywhere, data access opt-in.** Admin Activity logs are always on and free;
  `ADMIN_READ` is cheap and is enabled for all services at the organization. `DATA_READ`/`DATA_WRITE`
  (`data_access_log_types`) can produce more logs than the workloads are worth.
- **Domain-restricted sharing last.** It is applied after the bindings in this stack so they are not
  refused; any later grant to an outside identity needs an exception on that project.
- **Groups on folders, not users on projects.** A project inherits access from its folder; moving it
  moves its access. Group emails are variables.
- **Budgets with email channels.** Cloud Billing budgets email billing administrators by default; the
  Monitoring email channels in the logging project add `budget_alert_emails`. Budgets alert, they do not
  stop spend.
- **Security Command Center.** SCC Standard comes with the organization at no cost and already reports
  misconfigurations (public buckets, open firewall rules, …). Premium or Enterprise (threat detection,
  attack paths, compliance reports) is a paid subscription activated for the organization in the console,
  not by Terraform. Once activated, add `google_scc_notification_config` to send findings to Pub/Sub for
  your alerting, and grant the security team `roles/securitycenter.adminViewer` at the organization.
- **What a bigger organisation adds.** **Cloud Foundation Fabric** (FAST stages: bootstrap, resource
  management, networking, security, project factory) or the Terraform example foundation: Shared VPC
  hosts per environment with hub-and-spoke networking, VPC Service Controls perimeters, Cloud KMS with
  Autokey, tag-based conditional org policies, Privileged Access Manager, essential contacts, Assured
  Workloads where regulation asks for it.

## What drives the cost

Folders, organization policies, IAM and budgets are free. Cloud Logging charges per GiB ingested into
the log bucket beyond the free allowance and per GiB-month retained beyond 30 days: Admin Activity and
`ADMIN_READ` audit logs are small, Data Access logs can be large. SCC Standard is free; Premium and
Enterprise are priced by usage. Everything else is in the projects themselves.

## Deploy

Prerequisites: Terraform ≥ 1.11; a Google Cloud organization (Cloud Identity or Workspace); a seed project
in the bootstrap folder with the Cloud Resource Manager, Cloud Billing, Billing Budgets, Org Policy,
Logging, Monitoring, Service Usage and IAM APIs enabled (`architectures/iam-keyless-ci/gcp` creates it
with the state bucket and CI identity); and an identity with Organization Administrator, Folder Admin,
Project Creator, Organization Policy Administrator, Logging Admin (organization) and Billing Account User
plus Billing Account Costs Manager on the billing account. Find the customer ID with
`gcloud organizations describe <org_id> --format='value(owner.directoryCustomerId)'`.

```bash
cd environments/org
cp terraform.tfvars.example terraform.tfvars   # org, billing account, customer ID, projects, groups
terraform init -backend-config=bucket=<state-bucket>
terraform plan -out tfplan
terraform apply tfplan
```

Folders and projects are protected (`deletion_protection`, `deletion_policy = "PREVENT"`); turn that
off in code before removing one on purpose.

## Checks

```bash
../../../scripts/check.sh architectures/landing-zone/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked google provider: folder tree, project placement,
billing and default network, enabled APIs, every organization policy and its value, sink scope and
destination, the bucket-scoped writer role, organization audit config, folder bindings, budgets and input
validation.
