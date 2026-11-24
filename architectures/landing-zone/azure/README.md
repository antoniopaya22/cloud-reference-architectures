# Landing zone on Azure

A management group hierarchy after the Azure landing zone reference, subscriptions placed (or created)
from a map, guardrails as assignments of built-in Azure Policy definitions, a central Log Analytics
workspace fed by policy, a budget per subscription and Entra ID group access on management groups.
One root (`environments/org`) authenticated in the management subscription.

```
Tenant root group
└── <project>                Allowed locations · RG tags required · Defender plans (DINE) · activity log → workspace (DINE)
    ├── <project>-platform
    │   ├── management        management subscription: Log Analytics workspace <project>-org-logs
    │   ├── connectivity
    │   └── identity
    ├── <project>-landingzones
    │   ├── corp              no public IPs, no NICs with public IPs
    │   └── online
    ├── <project>-sandbox
    └── <project>-decommissioned
```

## What gets created

| File | Resources |
|---|---|
| `stack/management_groups.tf` | Intermediate root, platform/{management,connectivity,identity}, landingzones/{corp,online}, sandbox, decommissioned; subscription aliases for map entries without an ID; subscription placement |
| `stack/policy.tf` | Policy assignments of built-in definitions, managed identities with the roles their definitions declare, one remediation task per DeployIfNotExists assignment |
| `stack/logging.tf` | Resource group and the central Log Analytics workspace (Entra ID only, retention from a variable) |
| `stack/budgets.tf` | Monthly budget per subscription: email at 80 % actual and 100 % forecast |
| `stack/iam.tf` | Role assignments for Entra ID groups (object IDs as variables) on management groups |

| Assignment | Built-in definition | Scope |
|---|---|---|
| `allowed-locations`, `allowed-rg-locations` | Allowed locations / … for resource groups | `<project>` |
| `require-tag-<key>` × 5 | Require a tag on resource groups | `<project>` |
| `deny-public-ip`, `deny-nic-public-ip` | Not allowed resource types (`publicIPAddresses`) / Network interfaces should not have public IPs | `corp` |
| `defender-arm`, `defender-keyvaults`, `defender-storage` | Configure Microsoft Defender for … (DeployIfNotExists, Security Admin) | `<project>` |
| `activity-log-to-law` | Configure Azure Activity logs to stream to specified Log Analytics workspace (DeployIfNotExists, Monitoring Contributor + Log Analytics Contributor) | `<project>` |

## Choices

- **One root, no dev/prod split.** There is one tenant hierarchy; environments are subscriptions in
  `corp`/`online`/`sandbox`. Stack-owned resources are named `<project>-org-…`.
- **An intermediate root under the tenant root group.** Nothing is assigned to the tenant root, so the
  landing zone can be moved, tested next to another one, or removed without touching tenant-wide
  settings. `parent_management_group_id` lets you nest it elsewhere.
- **Built-in definitions only.** No custom definitions to version and migrate; the GUIDs in `policy.tf`
  are fixed by Microsoft and their display names sit next to them. ALZ's custom policies (sandbox
  network isolation, deny-all in decommissioned, …) are where a bigger setup starts adding its own.
- **DeployIfNotExists done completely.** Each DINE assignment gets a system-assigned identity, exactly
  the roles its definition lists (granted at the assignment scope) and a remediation task, because DINE
  only acts on resources created or changed after assignment.
- **Activity logs, not every resource log.** Subscription activity logs are small and are the audit
  trail of the control plane. Resource logs for everything (the built-in "allLogs" initiatives) can
  cost more than the resources; enable them per workload.
- **Defender plans that charge per use.** Resource Manager, Key Vault and Storage (activity monitoring)
  cost little for a small estate. Servers, SQL and Containers are one variable away (`defender_plans`);
  Defender CSPM is left out because its DINE definition needs Owner.
- **Adopt subscriptions first, create them optionally.** Existing subscriptions are moved into the
  hierarchy by ID. Creating them through an alias needs an EA enrollment account or MCA invoice section
  (`billing_scope_id`) and a matching role on it; without it the stack only adopts.
  `prevent_cancellation_on_destroy` stops a removed map entry from cancelling a subscription.
- **Access on management groups, by Entra ID group.** Never on resources and never to users, so moving
  a subscription moves its access. Use PIM for groups for standing Owner assignments.
- **One provider.** Management groups, policy, role assignments and budgets are addressed by scope, so
  only the workspace depends on the provider's subscription (the management subscription). A `check`
  warns if the provider's subscription is not one placed in `management`.
- **What a bigger organisation adds.** The **Azure Landing Zones accelerator** (Azure Verified Modules
  `avm-ptn-alz` or the Bicep equivalent): the full ALZ policy library, hub-and-spoke or Virtual WAN with
  Azure Firewall, DDoS protection and private DNS zones in `connectivity`, Azure Monitor Agent with data
  collection rules, Azure Monitor baseline alerts, Microsoft Sentinel on the workspace, a subscription
  vending module and PIM.

## What drives the cost

Management groups, policy, role assignments and budgets are free. Defender for Cloud is billed per
protected resource or transaction for each enabled plan, in every subscription. The workspace charges per
GB ingested (activity logs are usually a few MB per subscription per day) and per GB retained beyond the
included 31 days. Set `log_daily_quota_gb` if you want a hard cap.

## Deploy

Prerequisites: Terraform ≥ 1.11; an identity (your own or the CI identity from
`architectures/iam-keyless-ci/azure`) with **Owner on the tenant root group** (or on the parent you set),
because the stack creates management groups, policy assignments and role assignments; the management
subscription; and, to create subscriptions, a role on the billing scope (EA: Enrollment account
subscription creator; MCA: Azure subscription creator on the invoice section). Elevated access for a
Global Administrator gives the first Owner on the tenant root.

```bash
cd environments/org
cp terraform.tfvars.example terraform.tfvars   # subscription_id, subscriptions, groups, emails
terraform init -backend-config=storage_account_name=<state-account> -backend-config=resource_group_name=<state-rg>
terraform plan -out tfplan
terraform apply tfplan
```

Remediation tasks start right after the role assignments; Azure may take a few minutes to propagate
them, so a remediation can report failures on its first run. Re-create it with
`terraform apply -replace='module.stack.azurerm_management_group_policy_remediation.this["<name>"]'`.

## Checks

```bash
../../../scripts/check.sh architectures/landing-zone/azure   # from the repository root
```

`stack/tests/stack.tftest.hcl` runs with a mocked azurerm provider: hierarchy and parents, subscription
placement and optional creation, assignment scopes and parameters (24-character name limit included),
managed identities, roles and remediation for every DeployIfNotExists assignment, the workspace,
budgets, group access and input validation.
