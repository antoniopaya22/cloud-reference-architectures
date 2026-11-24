# Keyless CI on AWS

The bootstrap that every other AWS stack relies on: an S3 bucket for Terraform state, the GitHub Actions
OIDC provider, and two IAM roles that GitHub Actions assumes without any stored key. A person applies it
once with their own credentials; from then on CI plans and applies the application stacks.

```
GitHub Actions job ──OIDC token──▶ STS AssumeRoleWithWebIdentity
  pull_request, plan.yml           ├─▶ acme-ci-plan   ReadOnlyAccess + read state, write *.tflock only
  environment production,          └─▶ acme-ci-apply  apply_policy_arns ∩ permissions boundary
  main, apply.yml                                        │
                                                         ▼
                        S3 "acme-tfstate-<account>-<region>"  versioned · SSE-KMS (own key) · TLS only
                                                              · public access blocked · old versions expire
```

## What gets created

| File | Resources |
|---|---|
| `stack/state.tf` | State bucket: versioning, SSE-KMS with the stack key (SSE-C blocked), public access block, bucket-owner-enforced ownership, lifecycle for old versions, TLS-only bucket policy that also denies the CI roles any bucket reconfiguration, history deletion or write to the bootstrap state; optional Object Lock (GOVERNANCE) |
| `stack/kms.tf` | Dedicated state key with yearly rotation; its policy denies the CI roles any key administration |
| `stack/oidc.tf` | GitHub OIDC provider for `token.actions.githubusercontent.com` (or a lookup of an existing one) |
| `stack/plan.tf` | Plan role: trusted for pull requests of one repository and the plan workflow file; `ReadOnlyAccess` plus state read and lock-file write |
| `stack/apply.tf` | Apply role: trusted for the protected environment, the protected branch and the apply workflow file; `apply_policy_arns` plus state read/write |
| `stack/boundary.tf` | Permissions boundary of the apply role (see below) |

## Choices

- **Who may assume what.** Both trust policies check `aud`, `sub`, `repository_id` and `repository_owner_id`
  (immutable, so a renamed or recreated repository with the same name never matches) and `job_workflow_ref`.
  The apply role also checks `ref = refs/heads/main`, and its `sub` is the one GitHub only issues to jobs that
  declare the `production` environment, which you limit to `main` and, if you want, to required reviewers.
  `job_workflow_ref` pins the file *and* the ref (`…/apply.yml@refs/heads/main`), so no other workflow on main,
  and no copy of apply.yml on another branch, can get the role.
- **The plan role is harmless by construction, not by trust.** A pull request can edit `plan.yml`, so the
  workflow check adds little there; what matters is that the role can only read. It may write `*.tflock`
  objects so plans still take the state lock. Forks get no OIDC token at all. `ReadOnlyAccess` reads object
  contents in S3 and DynamoDB items; if that is too much for your account, replace it in `plan_policy_arns`
  with `ViewOnlyAccess` plus what your stacks need to refresh.
- **The apply role cannot widen its own permissions.** Its boundary allows `*` (so `apply_policy_arns` decide
  what it may do) and then denies, whatever is attached later:
  - any IAM change to the two CI roles, the OIDC provider and the boundary policy itself, including `PassRole`;
  - removing a permissions boundary from any role or user;
  - creating a role or user (or setting a boundary) **unless it carries this same boundary**
    (`require_boundary_on_new_roles`). Without this, apply could create an unbounded admin role, pass it to a
    Lambda function and act through it. With it, application stacks must set
    `permissions_boundary = <apply_permissions_boundary_arn>` on every role they create;
  - access keys, console passwords and service-specific credentials;
  - deleting or reconfiguring the state bucket (policy, versioning, lifecycle, encryption, public access block,
    object lock, replication, ACLs), deleting object versions, bypassing retention, writing the bootstrap
    state under `<project>/iam-keyless-ci/`;
  - administering the state key.
  The bucket policy and the key policy repeat the state rules on the resource side, so they hold even if the
  boundary were detached by someone else.
- **No thumbprint.** AWS validates GitHub's issuer against its own trusted CAs; `thumbprint_list` is optional
  since provider 5.81 and ignored for this issuer.
- **Immutable subjects.** Repositories created, renamed or transferred after 2026-07-15 send
  `repo:<owner>@<owner_id>/<repo>@<repo_id>:…`; older ones keep `repo:<owner>/<repo>:…` until you opt in (repository
  or organisation OIDC settings). `github_immutable_subject` must match what your repository sends.
- **Object Lock is optional** (`object_lock_enabled`, decided when the bucket is created): GOVERNANCE mode keeps
  every state version for `object_lock_retention_days`. The S3 lock file still works (deleting it only adds a
  delete marker).
- **Names omit the environment.** The roles and the bucket serve every environment, so they are
  `<project>-ci-plan`, `<project>-ci-apply` and `<project>-tfstate-<account>-<region>`; the tags say
  `environment = bootstrap`.

## What drives the cost

A fixed monthly fee for the KMS key, S3 storage of a few megabytes of state and its old versions, and S3/KMS
requests on every plan and apply. IAM roles and the OIDC provider are free. In practice: the key.

## Deploy

Prerequisites: Terraform ≥ 1.11, administrator credentials in the target account (once), and the GitHub IDs:

```bash
gh api orgs/acme --jq .id               # github_owner_id (users/<name> for a personal account)
gh api repos/acme/infra --jq .id        # github_repository_id
```

```bash
cd environments/bootstrap
cp terraform.tfvars.example terraform.tfvars          # account, repository, IDs, apply_policy_arns

# 1. first apply with local state (the bucket does not exist yet)
echo 'terraform { backend "local" {} }' > backend_override.tf
terraform init
terraform plan -out tfplan && terraform apply tfplan

# 2. move this root's state into the bucket it created
rm backend_override.tf
terraform init -migrate-state -backend-config=bucket="$(terraform output -raw state_bucket)"
rm terraform.tfstate*
```

Then in GitHub:

1. Copy `../github-actions/aws/plan.yml` and `apply.yml` to `.github/workflows/` (the roles trust those paths).
2. Create the environment `production`: deployment branches = `main` only; add required reviewers if you want a
   human between merge and apply.
3. Protect `main`: pull request and review required, no force pushes.
4. Set the variables listed at the top of each workflow (role ARNs, account, region, state bucket).

Application stacks use `-backend-config=bucket=<state_bucket>` and the key `<project>/<case>/<env>.tfstate`, and
set `permissions_boundary` on every IAM role they create while `require_boundary_on_new_roles` is on.

## Break-glass

Terraform does not manage human access; keep it outside this stack and outside CI.

- **Who:** two or more named people with a separate, MFA-protected identity (IAM Identity Center permission set
  or a role in the organisation management account), never used day to day.
- **When:** CI is down or compromised, the boundary blocks a legitimate change, or a CI role must be revoked
  (delete the role's trust or the OIDC provider; existing sessions expire within `session_duration_seconds`).
- **How it is watched:** an alarm on any `AssumeRole` into the break-glass role (CloudTrail + EventBridge),
  a ticket for every use, and a review afterwards.
- **What stays manual:** changing this bootstrap stack itself. It is applied by a person, from a laptop or a
  one-off session, with the break-glass identity or an equivalent administrator role.

## Checks

```bash
../../../scripts/check.sh architectures/iam-keyless-ci/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked AWS provider: names, the trust conditions of both roles
(subject, IDs, workflow file, branch), the boundary statements, the state bucket hardening, optional Object
Lock, reuse of an existing OIDC provider and input validation are verified without an account.
