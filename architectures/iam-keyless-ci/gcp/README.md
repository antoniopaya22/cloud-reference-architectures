# Keyless CI on Google Cloud

The bootstrap that every other Google Cloud stack relies on: a Cloud Storage bucket for Terraform state, a
Workload Identity pool that trusts GitHub Actions for one repository, and two service accounts that CI
impersonates without any key. A person applies it once with their own credentials, in a dedicated bootstrap
project; from then on CI plans and applies the application stacks in the workload projects.

```
GitHub Actions job ──OIDC token──▶ STS ── pool "acme-ci-github" / provider "github"
                                         condition: repository_id, repository_owner_id, sub, ci_role != none
                                         attribute.ci_role = plan | apply | none
  pull_request, plan.yml            ci_role/plan  ─▶ acme-ci-plan   roles/viewer in workload projects
  environment production, main,                                     + read state, write *.tflock only
  apply.yml@refs/heads/main         ci_role/apply ─▶ acme-ci-apply  apply_roles in workload projects
                                                                    + read/write state except bootstrap
bootstrap project: bucket "acme-tfstate-<suffix>"  versioned · uniform access · public access prevented
                                                   · soft delete · old generations expire · CMEK optional
```

## What gets created

| File | Resources |
|---|---|
| `stack/main.tf` | APIs (IAM, IAM Credentials, STS, Storage, Resource Manager); a check that warns when a workload project is the bootstrap project |
| `stack/state.tf` | State bucket (`deletion_policy = PREVENT`) and its IAM: plan reads and may create/delete only `*.tflock`; apply reads and writes every object except under `<project>/iam-keyless-ci/`; optional CMEK with the Cloud Storage service agent's key binding |
| `stack/wif.tf` | Workload Identity pool and GitHub OIDC provider with the attribute condition and the `ci_role` mapping |
| `stack/identity.tf` | Plan and apply service accounts, `roles/iam.workloadIdentityUser` for their principal set, their roles in the workload projects |
| `stack/deny.tf` | Optional IAM deny policy on the bootstrap project |

## Choices

- **One attribute that says which role a token may play.** A principal set can filter on a single attribute,
  but each role needs several claims, so the provider computes `attribute.ci_role`:
  - `plan` when `event_name = pull_request`, `sub = repo:<owner>@<id>/<repo>@<id>:pull_request` and
    `job_workflow_ref` starts with `<owner>/<repo>/.github/workflows/plan.yml@refs/pull/`;
  - `apply` when `sub = …:environment:production`, `ref = refs/heads/main` and
    `job_workflow_ref = <owner>/<repo>/.github/workflows/apply.yml@refs/heads/main`;
  - `none` otherwise, and the provider's attribute condition refuses `none`, any other repository ID or owner ID,
    and any other subject. Each service account trusts exactly `…/attribute.ci_role/plan` or `…/apply`.
- **The plan service account is harmless by construction.** A pull request can edit `plan.yml`, so the
  workflow check adds little there; what matters is that the account only reads. Forks get no OIDC token at all.
- **Immutable subjects.** Repositories created, renamed or transferred after 2026-07-15 send
  `repo:<owner>@<owner_id>/<repo>@<repo_id>:…`; older ones keep `repo:<owner>/<repo>:…` until you opt in. Set
  `github_immutable_subject` to match. `google.subject` is limited to 127 bytes, which very long owner plus
  repository names can exceed.
- **Keeping apply away from the CI identities and the state.**
  1. *Separate project.* The pool, the service accounts and the bucket live in the bootstrap project; apply's
     roles are granted only in `workload_project_ids`. In the bootstrap project the CI accounts hold nothing but
     the conditional bucket bindings, so they cannot change a service account, the pool, the provider or the
     bucket, nor impersonate anything (no `iam.serviceAccountAdmin`, `iam.serviceAccountTokenCreator` or
     `resourcemanager.projectIamAdmin` there). A `check` warns if a workload project is the bootstrap project.
  2. *IAM deny policy* (`enable_deny_policy`). Deny beats any allow: both CI accounts cannot delete, update,
     disable or set IAM on service accounts, create keys, change the pool or the provider, delete, update or set
     IAM on buckets, or set the project's IAM policy, in the bootstrap project, even if someone later grants
     them a broad role there. It needs `roles/iam.denyAdmin` on the organisation, which is why it is off by
     default.
  3. *Conditional state access.* Apply writes every state except this stack's own (`<project>/iam-keyless-ci/`);
     plan writes only lock files.
  `roles/owner` is refused in `apply_roles`. `roles/editor` (the default) cannot set IAM policies; add the
  narrow admin roles your stacks need (for example `roles/secretmanager.admin` to bind a secret to a runtime
  service account).
- **CMEK is optional.** Google-managed encryption by default; set `kms_key_name` to a key in the bucket's
  location and the stack grants the Cloud Storage service agent the right to use it. Creating the key ring here
  would make it undeletable with the stack (key rings cannot be deleted).
- **Names omit the environment.** The pool, the service accounts and the bucket serve every environment:
  `<project>-ci-github`, `<project>-ci-plan`, `<project>-ci-apply`, `<project>-tfstate-<suffix>`; the labels say
  `environment = bootstrap`. A deleted pool keeps its ID for 30 days, so pick the project name once.

## What drives the cost

Cloud Storage for a few megabytes of state and its old generations (multi-region class), operations on every
plan and apply, and Cloud KMS key versions and operations if you use CMEK. Workload Identity Federation, STS and
service accounts are free. In practice: cents per month.

## Deploy

Prerequisites: Terraform ≥ 1.11; a bootstrap project; Owner on it and on each workload project (once);
`roles/iam.denyAdmin` on the organisation if you enable the deny policy; and the GitHub IDs:

```bash
gh api orgs/acme --jq .id               # github_owner_id (users/<name> for a personal account)
gh api repos/acme/infra --jq .id        # github_repository_id
```

```bash
cd environments/bootstrap
cp terraform.tfvars.example terraform.tfvars          # bootstrap project, repository, IDs, workload projects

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

1. Copy `../github-actions/gcp/plan.yml` and `apply.yml` to `.github/workflows/` (the pool maps those paths).
2. Create the environment `production`: deployment branches = `main` only; add required reviewers if you want a
   human between merge and apply.
3. Protect `main`: pull request and review required, no force pushes.
4. Set the variables listed at the top of each workflow (provider name, service accounts, state bucket).

Application stacks use `-backend-config=bucket=<state_bucket>` and the prefix `<project>/<case>/<env>`.

## Break-glass

Terraform does not manage human access; keep it outside this stack and outside CI.

- **Who:** two or more named people in a dedicated group with time-bound, approved access to Owner on the
  projects (Privileged Access Manager entitlements, or IAM conditions with an expiry), with security keys.
  Organisation administrators stay a separate, rarely used set of accounts.
- **When:** CI is down or compromised, the deny policy blocks a legitimate change, or a CI identity must be
  revoked (disable the provider or the pool: no new tokens; access tokens already issued live up to an hour).
- **How it is watched:** alerts on PAM grants and on Admin Activity audit logs of the bootstrap project, a ticket
  for every use, and a review afterwards.
- **What stays manual:** changing this bootstrap stack itself, applied by a person with an elevated role.

## Checks

```bash
../../../scripts/check.sh architectures/iam-keyless-ci/gcp   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked Google provider: names, the attribute condition and the
`ci_role` mapping, the principal set of each service account, the roles per workload project, the conditional
state access, the bucket hardening, CMEK and the deny policy, the shared-project check and input validation are
verified without a project.
