# Keyless CI on Azure

The bootstrap that every other Azure stack relies on: a storage account for Terraform state and two
user-assigned managed identities that GitHub Actions uses through federated credentials, with no client secret
anywhere. A person applies it once with their own credentials; from then on CI plans and applies the
application stacks.

```
GitHub Actions job ──OIDC token──▶ Entra ID (federated credential, exact subject match)
  repo:…:pull_request             ├─▶ acme-ci-plan   Reader @ plan_scope + Storage Blob Data Reader (tfstate)
  repo:…:environment:production   └─▶ acme-ci-apply  Contributor @ apply_scope + Storage Blob Data Contributor (tfstate)
                                                     [+ RBAC Administrator, constrained to listed roles]
resource group "acme-ci"  ── CanNotDelete lock · identities ReadOnly-locked · policy: no shared keys
  └─ storage "acmetfstate<suffix>"  Entra ID only · TLS 1.2 · GZRS · versioning · soft delete · old versions expire
       ├─ tfstate            every application stack
       └─ tfstate-bootstrap  this stack only (no CI role)
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | Resource group; a check that warns when `apply_scope` contains it |
| `stack/state.tf` | Storage account (shared keys off, Entra ID only, no public blobs, no local users, TLS 1.2, GZRS, versioning, change feed, blob and container soft delete), `tfstate` and `tfstate-bootstrap` containers, lifecycle policy deleting old versions, optional blob diagnostic logs, policy assignment denying shared key access, the deployer's data role on the bootstrap container |
| `stack/identity.tf` | Plan and apply managed identities, each with one GitHub federated credential |
| `stack/roles.tf` | Plan: `Reader` at `plan_scope`, `Storage Blob Data Reader` on `tfstate`. Apply: `apply_roles` at `apply_scope`, `Storage Blob Data Contributor` on `tfstate`, optional constrained `Role Based Access Control Administrator` |
| `stack/locks.tf` | `CanNotDelete` on the resource group, `ReadOnly` on both identities |

## Choices

- **Managed identities, not app registrations.** They are ordinary Azure resources (no Entra directory role
  needed to create them, no azuread provider), they cannot hold a secret or a certificate, and they go away
  with the resource group. App registrations would only be worth it for flexible federated credentials
  (wildcard and multi-claim matching, still in preview).
- **What Azure can check, and what GitHub must.** A federated credential matches `sub` exactly, nothing else.
  The subjects include the immutable owner and repository IDs (`repo:<owner>@<id>/<repo>@<id>:…`, the default
  for repositories created, renamed or transferred after 2026-07-15; set `github_immutable_subject = false` for
  older ones until you opt in), plus `pull_request` for plan and `environment:production` for apply. Azure cannot
  also check the branch or the workflow file, so for apply those come from GitHub: the `production` environment
  must allow deployments from `main` only, `main` must be protected, and only `apply.yml` should declare the
  environment. Customising the subject template to include `job_workflow_ref` would pin the file, but it changes
  the subject of every workflow in the repository, including pull requests, whose ref changes with each PR.
- **Plan reads state without locking it.** The azurerm backend locks by leasing the state blob, and a lease is
  a blob *write*; Storage Blob Data Reader does not include it and no role condition can single out leases. So
  the plan workflow runs `terraform plan -lock=false`. The worst case is a plan computed against a state that
  an apply is changing at that moment; apply always locks.
- **Keeping apply away from the CI identities and the state.** Azure has no deny assignment you can create
  yourself (they come only from managed applications and deployment stacks), so the controls are:
  1. *Scope.* Apply's roles live at `apply_scope`. Put the workloads in another subscription (or at least
     another resource group) and Contributor there cannot reach the bootstrap group at all. A `check` warns when
     `apply_scope` contains it.
  2. *No role assignments.* Contributor cannot write role assignments, so apply cannot grant itself anything.
     Application stacks that grant data roles to their own managed identities get
     `Role Based Access Control Administrator` with a condition: only the roles in `apply_assignable_roles`, only
     to service principals, never to the two CI identities. Owner, User Access Administrator and RBAC
     Administrator are refused in `apply_roles`.
  3. *Locks.* Contributor has no `Microsoft.Authorization/locks/*`: it cannot delete the locked group, its
     storage account or its identities, nor add or change a federated credential on the read-only identities.
  4. *Policy.* The built-in "Storage accounts should prevent shared key access" in Deny mode keeps account keys off
     even for someone with Contributor on the group.
  5. *Separate container.* This stack's own state is in `tfstate-bootstrap`, where the CI identities have no role.
  If you want an Azure-native deny on top, deploy this stack's resources through a deployment stack with
  `denySettings` (DenyWriteAndDelete, excluding the break-glass group); Terraform cannot create that today.
- **Public endpoint, Entra ID only.** GitHub-hosted runners have no fixed IPs, so the account stays reachable
  but accepts only Entra ID tokens. Set `allowed_ip_ranges` when your runners have known egress, or use
  self-hosted runners with a private endpoint.
- **Names omit the environment.** The identities and the account serve every environment: `<project>-ci-plan`,
  `<project>-ci-apply`, `<project>tfstate<suffix>`; the tags say `environment = bootstrap`.

## What drives the cost

Storage of a few megabytes of state and its versions in GZRS, change feed records and storage transactions on
every plan and apply, and diagnostic log ingestion if you enable it. Managed identities, federated credentials,
role assignments, locks and the policy assignment are free. In practice: cents per month.

## Deploy

Prerequisites: Terraform ≥ 1.11, Owner on the bootstrap subscription and on `apply_scope` (once: the stack writes
role assignments, locks and a policy assignment), and the GitHub IDs:

```bash
gh api orgs/acme --jq .id               # github_owner_id (users/<name> for a personal account)
gh api repos/acme/infra --jq .id        # github_repository_id
az provider register --namespace Microsoft.ManagedIdentity   # and any provider your stacks use: plan cannot register them
```

```bash
cd environments/bootstrap
cp terraform.tfvars.example terraform.tfvars          # subscription, repository, IDs, apply_scope

# 1. first apply with local state (the storage account does not exist yet)
echo 'terraform { backend "local" {} }' > backend_override.tf
terraform init
terraform plan -out tfplan && terraform apply tfplan

# 2. move this root's state into the tfstate-bootstrap container
rm backend_override.tf
terraform init -migrate-state -backend-config=storage_account_name="$(terraform output -raw state_storage_account_name)"
rm terraform.tfstate*
```

Then in GitHub:

1. Copy `../github-actions/azure/plan.yml` and `apply.yml` to `.github/workflows/`.
2. Create the environment `production`: deployment branches = `main` only (this is the branch control on Azure);
   add required reviewers if you want a human between merge and apply.
3. Protect `main`: pull request and review required, no force pushes.
4. Set the variables listed at the top of each workflow (tenant, subscription, client IDs, state account).

Application stacks use container `tfstate`, key `<project>/<case>/<env>.tfstate` and `use_azuread_auth = true`.

To change the identities or destroy the stack: set `lock_bootstrap_resources = false` and apply first; remove
the `prevent_destroy` blocks in `stack/state.tf` only if you really mean to delete every state.

## Break-glass

Terraform does not manage human access; keep it outside this stack and outside CI.

- **Who:** two or more named people in a dedicated Entra ID group, eligible (not active) for Owner on the
  subscriptions through Privileged Identity Management, with approval and phishing-resistant MFA. Keep one or two
  cloud-only emergency accounts excluded from Conditional Access lockout, as Microsoft recommends.
- **When:** CI is down or compromised, a lock or the policy blocks a legitimate change, or a CI identity must be
  revoked (delete its federated credential; tokens already issued stay valid for about an hour).
- **How it is watched:** alerts on PIM activations and sign-ins of the emergency accounts, a ticket for every use,
  and a review afterwards.
- **What stays manual:** changing this bootstrap stack itself, applied by a person with an elevated role.

## Checks

```bash
../../../scripts/check.sh architectures/iam-keyless-ci/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked azurerm provider: names, the federated subjects, issuer and
audience, the role of each identity and its scope, the state account hardening, the locks, the separation of the
bootstrap container, the constrained delegation condition, the scope check and input validation are verified
without a subscription.
