# Landing zone on AWS

AWS Organizations with an OU tree, member accounts from a map, guardrails as SCPs and a tag policy,
an organization CloudTrail in a log-archive account, GuardDuty and Security Hub run from a security
account, IAM Identity Center permission sets, and a budget per account. One root (`environments/org`)
applied with management-account credentials.

```
Root ── SCPs: deny leaving · protect security services · deny root user · region allow-list · tag policy
├── Security ─────── log-archive  (trail bucket + KMS key)      security (GuardDuty / Security Hub admin)
├── Infrastructure ─ shared-services …
├── Workloads
│   ├── Prod ─────── workload-prod …
│   └── NonProd ──── workload-nonprod …
├── Sandbox ──────── sandbox …
└── Suspended ────── SCP deny-all; accounts wait here to be closed

management account: Organizations, organization trail ──▶ s3://<project>-org-cloudtrail-<log-archive-id>
                    Identity Center (Admin · PowerUser · ReadOnly · Billing), budgets per account
```

## What gets created

| File | Resources | Applied in |
|---|---|---|
| `stack/organization.tf` | Organization (all features, SCP + tag policies, trusted access), OUs Security, Infrastructure, Workloads/{Prod,NonProd}, Sandbox, Suspended, member accounts from `accounts`, centralised root access | management |
| `stack/policies.tf` | SCPs: deny leaving the organization, deny stopping CloudTrail/GuardDuty/Config/Security Hub, region allow-list with global-service exceptions, deny the root user, deny everything in Suspended; tag policy for the repository's tag keys | management |
| `stack/logging.tf` | KMS key (rotating) and S3 bucket for the trail: versioned, public access blocked, bucket-owner-enforced, TLS-only policy, lifecycle, optional Object Lock | log-archive |
| `stack/logging.tf` | Organization trail: multi-region, global events, log file validation, encrypted with the log-archive key | management |
| `stack/security.tf` | GuardDuty detector and Security Hub in the security account; delegated-administrator designations; organization configuration auto-enabling both for every account | security + management |
| `stack/identity_center.tf` | Permission sets Admin (1 h), PowerUser (4 h), ReadOnly (8 h), Billing (4 h) and group assignments from `identity_center_assignments` | management |
| `stack/budgets.tf` | Monthly cost budget per member account: email at 80 % actual and 100 % forecast | management |
| `stack/providers.tf` | The two member-account providers (`aws.log_archive`, `aws.security`) | — |

### Management account vs delegated accounts

The root holds **management-account credentials only**. Everything that changes the organization itself
(OUs, accounts, SCPs, trail, delegated-admin designations, Identity Center, budgets) must run there.
Two parts must run *inside* member accounts, and `stack/providers.tf` reaches them by assuming
`OrganizationAccountAccessRole`, the role Organizations creates in every new account and trusts from the
management account:

- `aws.log_archive` → the trail's bucket and KMS key, so no workload account and nobody in the
  management account can alter or delete the audit trail by accident.
- `aws.security` → GuardDuty and Security Hub organization settings, which only the delegated
  administrator can change.

Each provider sets `allowed_account_ids`, and a `check` block warns at plan time if either one is
authenticated in an account other than the one this stack created under that key.

## Choices

- **One root, no dev/prod split.** There is one organization; its "environments" are the OUs. The root is
  called `org`, so stack-owned resources are named `<project>-org-…`; accounts are named
  `<project>-<key>` because the key already says what they are (`workload-prod`).
- **Member-account providers inside the stack.** Terraform cannot validate or test a module that only
  declares `configuration_aliases`, and the repository's gates validate every `stack/` on its own. Keeping
  the two provider blocks in `stack/providers.tf` also puts the cross-account wiring next to the resources
  it serves. The stack cannot be used with `count`/`for_each`, which a landing zone never needs.
- **Two-phase first apply.** The member-account providers need account IDs that only exist after the
  accounts are created, so the first apply targets the accounts and the second does everything else
  (see Deploy). A targeted plan never configures providers it does not need.
- **SCPs exempt one role.** The region and security-service guardrails don't apply to
  `OrganizationAccountAccessRole` (`scp_exempt_role_names`), so Terraform can still manage GuardDuty and
  global setups. People use Identity Center roles, which are never exempt.
- **No root users.** Centralised root access removes root credentials from member accounts, and the
  `deny-root-user` SCP blocks root sessions too. For the rare root-only task (unlocking a bucket policy),
  detach that SCP from the account, use `sts:AssumeRoot` from the management account, and re-attach it.
- **Region allow-list with AWS's list of global services** (IAM, Organizations, CloudFront, Route 53,
  billing, support …). Add a region to `allowed_regions` before using it; GuardDuty and Security Hub are
  regional, so add a provider pair per extra region if you open more than one.
- **Tag policy, not a tag-requiring SCP.** The tag policy fixes key spelling and the allowed `environment`
  values, rejecting bad values only on `tag_policy_enforced_for` (EC2 by default). Requiring tags through
  SCP `aws:RequestTag` conditions breaks many services; the pipelines' `default_tags` set them.
- **Object Lock is optional** (`log_object_lock_days`) because it must be decided when the bucket is
  created and cannot be undone. `GOVERNANCE` lets a privileged principal delete early; `COMPLIANCE`
  lets nobody.
- **Security Hub in local configuration** with the default standards (AWS Foundational Security Best
  Practices). Most Security Hub controls need AWS Config recording in each account, which this stack does
  not deploy: the SCP only protects Config once you add it (Control Tower or a service-managed
  CloudFormation StackSet are the usual ways).
- **Identity Center groups come from your IdP.** Assignments look groups up by display name. The
  Identity Center instance is enabled once in the console; there is no API to create it for an
  organization.
- **What a bigger organisation adds.** **AWS Control Tower** (account factory, managed controls,
  Config everywhere, drift detection) or Account Factory for Terraform; resource control policies for a
  data perimeter; Config conformance packs and an aggregator; Inspector, Macie, Detective and Security
  Lake; IPAM, Transit Gateway and centralised egress in a network account; backup policies; a delegated
  administrator for Identity Center and CloudFormation StackSets so the management account runs nothing
  but billing.

## What drives the cost

GuardDuty (per account: CloudTrail and VPC/DNS events analysed) and Security Hub (per security check per
account per region) are the main recurring costs and grow with the number of accounts and activity. The
first copy of management events in the organization trail is free; S3 storage of the logs (Glacier
Instant Retrieval after 90 days) and one KMS key per month follow. Organizations, SCPs, tag policies and
Identity Center have no charge. Budgets are created in the management account; beyond the free
allowance each one costs a few cents a month.

## Deploy

Prerequisites: Terraform ≥ 1.11; an AWS account that will become the **management account** (nothing
else runs there); IAM Identity Center enabled in the home region; credentials in the management account
(your own, or the CI role from `architectures/iam-keyless-ci/aws`, which also needs `sts:AssumeRole` on
`arn:aws:iam::*:role/OrganizationAccountAccessRole`). If an organization already exists, import it first:
`terraform import module.stack.aws_organizations_organization.this <o-id>`.

```bash
cd environments/org
cp terraform.tfvars.example terraform.tfvars   # management_account_id, accounts, assignments, emails
terraform init -backend-config=bucket=<state-bucket>

# 1. Organization, OUs and accounts only (the member-account providers are not used yet).
terraform apply -target=module.stack.aws_organizations_account.member

# 2. Copy the new IDs into terraform.tfvars: log_archive_account_id and security_account_id.
terraform output account_ids

# 3. Everything else: SCPs, trail, delegated administrators, Identity Center, budgets.
terraform plan -out tfplan
terraform apply tfplan
```

New accounts take a few minutes before their `OrganizationAccountAccessRole` can be assumed; if step 3
fails on `AssumeRole`, wait and re-run. Adding an account later is a single apply. To retire an account,
move it to `suspended`, close it in the console, then remove it from the map.

## Checks

```bash
../../../scripts/check.sh architectures/landing-zone/aws   # from the repository root
```

`stack/tests/stack.tftest.hcl` mocks the three provider configurations with different account IDs:
OU tree and account placement, SCP targets and contents (region list, global exceptions, deny-all on
Suspended), the tag policy, trail and bucket settings (organization-wide, KMS, TLS-only, optional Object
Lock), delegated administrators in the security account, Identity Center expansion and budgets, plus
input validation.
