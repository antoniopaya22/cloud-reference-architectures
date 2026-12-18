<!-- Generated from https://antoniopaya22.github.io/en/architecture/iam-keyless-ci/ content. Edit the website source, then re-export. -->
# Identity and access: people, workloads and keyless CI

Let people, pipelines and applications reach the cloud with federated identities and short-lived credentials, with no static keys stored anywhere, temporary privileges and everything audited.

Interactive diagram with a platform switcher: <https://antoniopaya22.github.io/en/architecture/iam-keyless-ci/>

## Diagram

```mermaid
flowchart LR
  people["People"]
  idp["IdP + SSO"]
  jit["Just-in-time access"]
  ci["CI/CD"]
  fed["OIDC federation"]
  ciid["Plan / apply identities"]
  workload["Workload"]
  wid["Workload identity"]
  secrets["Secrets"]
  res["Resources"]
  audit["Audit"]
  people -->|"MFA"| idp
  idp --> jit
  jit --> res
  ci -->|"OIDC token"| fed
  fed --> ciid
  ciid --> res
  workload --> wid
  wid --> secrets
  res -.-> audit
```

## Requirements

- No person, pipeline or application uses long-lived access keys.
- People sign in through SSO with MFA and get permissions by group; production privileges are temporary.
- The pipeline only gets credentials for its repository, branch and workflow, and the deploy identity cannot widen its own permissions.
- Every workload has its own identity with the permissions it uses, and secrets are read at runtime.
- There is a tested emergency access path that does not depend on the IdP, and using it raises an alert.
- Every action on resources lands in an audit log that workload administrators cannot delete.

## Exercise: decide before you read on

**Two CI jobs, one identity each: which one may apply a change?**

A pull request runs `terraform plan` and posts the diff. After review and merge, a second job on `main` runs `terraform apply`. Both get cloud credentials from GitHub's OIDC token; no keys are stored anywhere.

1. The plan job: which token claims must the cloud check, and what may it write?
2. The apply job: which claims, and what stops it from widening its own permissions?
3. Which evidence would you ask for before approving the design?

Write down your answer, then open it.

<details>
<summary>Show the answer</summary>

- **Plan** trusts only `pull_request` tokens of this repository, checked by immutable owner and repository IDs, and only the plan workflow file. It reads the cloud and may write state lock files, nothing else.
- **Apply** trusts only the protected `production` environment, from `apply.yml` on `main`. The environment requires reviewers and deploys from `main` only.
- **Apply cannot widen itself.** A boundary denies changes to the CI identities and to their trust, and the bootstrap stack that creates them stays out of CI's reach.
- **Evidence:** offline tests that assert each of these conditions, and a named reviewer for every change to the bootstrap stack.

How each platform enforces it:

- **On-premises.** OpenBao's `jwt` auth method checks the same claims through `bound_claims` (repository, branch, environment) on one role per job.
- **AWS.** The role's trust policy checks `sub`, `job_workflow_ref` and `repository_id`; a permissions boundary boxes in apply and every role it creates.
- **Azure.** In this stack the federated credential matches the subject string only. The branch and the reviewers come from the GitHub environment's protection rules, and a lock stops anyone adding new federated credentials.
- **Google Cloud.** One CEL attribute condition on the provider checks repository, owner, event, branch and workflow, and maps each token to a CI role; tokens that map to none are refused.

A test you can inspect: [aws/stack/tests/stack.tftest.hcl · apply_role_is_bound_to_branch_environment_and_workflow](https://github.com/antoniopaya22/cloud-reference-architectures/blob/main/architectures/iam-keyless-ci/aws/stack/tests/stack.tftest.hcl#L69-L88)

What these tests cannot answer: The mocks prove that the trust policy says the right thing. They cannot prove that GitHub issues the claims you expect for your repository (after a rename or a transfer, or with a customised subject claim), or that the environment's protection rules are switched on. Only a real token exchange answers that.

</details>

Taking this to a design review? Use the [one-page review sheet](https://antoniopaya22.github.io/en/architecture/iam-keyless-ci/review/): decision, alternatives, when to switch, evidence and date.

## Services by platform

| Piece | On-premises | AWS | Azure | Google Cloud |
|---|---|---|---|---|
| IdP + SSO | Keycloak | IAM Identity Center | Microsoft Entra ID | Cloud Identity |
| Just-in-time access | Grupos + RBAC | Identity Center + TEAM | Entra PIM | Privileged Access Mgr |
| OIDC federation | OpenBao JWT auth | IAM OIDC provider | Federated credentials | Workload Identity Fed. |
| Plan / apply identities | OpenBao policies | IAM roles | Managed identities | Service accounts |
| Workload | Pod · function · VM | Pod · function · VM | Pod · function · VM | Pod · function · VM |
| Workload identity | SPIFFE / SPIRE | EKS Pod Identity | Workload Identity | GKE Workload Identity |
| Secrets | OpenBao (dynamic) | Secrets Manager | Key Vault | Secret Manager |
| Resources | Kubernetes / VMs | AWS accounts | Subscriptions | Projects |
| Audit | Wazuh | AWS CloudTrail | Activity Log | Cloud Audit Logs |

## Implementation

| Platform | Folder | Status |
|---|---|---|
| On-premises | — | `docs` |
| AWS | [`aws/`](aws/) | `validated` |
| Azure | [`azure/`](azure/) | `validated` |
| Google Cloud | [`gcp/`](gcp/) | `validated` |

Status labels are defined in [docs/conventions.md](../../docs/conventions.md#status-labels).

## Options by cost and scope

Cost is relative monthly cost (€ to €€€€); operations is the effort to run it (● to ●●●).

| Option | For whom | Cost | Ops | On-premises | AWS | Azure | Google Cloud | Trade-offs |
|---|---|---|---|---|---|---|---|---|
| **Small team** | One or two accounts or subscriptions, one infrastructure repository and a handful of administrators. | € | ● | Keycloak with WebAuthn, groups mapped to Kubernetes RBAC and a single-node OpenBao with JWT auth for GitHub Actions. | IAM Identity Center with two or three permission sets, the GitHub OIDC provider with plan and apply roles, and task roles or Pod Identity for workloads. | Entra ID with Conditional Access and MFA, two managed identities with federated credentials for plan and apply, and Key Vault. | Cloud Identity with groups, one Workload Identity Federation pool with two service accounts, and Secret Manager. | Administrators hold standing privileges and audit stays in the native service without correlation; acceptable while the team is small and everyone knows each other. |
| **Organisation with separate environments** | Several teams, production in its own accounts or subscriptions, and a duty to prove who changed what. | €€ | ●● | Highly available Keycloak federated with the directory, clustered OpenBao with dynamic secrets and SPIRE for workloads. | Identity Center with IdP groups through SCIM, temporary access with TEAM or a partner, CI roles per account and an organisation CloudTrail in the log archive account. | Entra PIM for production roles, Workload Identity on AKS and the Activity Log of every subscription in a central Log Analytics workspace. | Privileged Access Manager for production, Workload Identity Federation per environment and an organisation log sink. | More moving parts and licences (PIM needs P2 or Governance); temporary access adds friction during incidents if approvals are not well designed. |
| **Regulated environment** | Sensitive data, external audits and mandatory phishing-resistant MFA and access reviews. | €€€ | ●●● | Mandatory passkeys or FIDO2 keys in Keycloak, OpenBao backed by an HSM, SPIRE federated across clusters and Wazuh shipping to a SIEM with immutable retention. | All of the above plus FIDO2 keys at the IdP, IAM Access Analyzer for unused permissions, GuardDuty and logs in S3 with Object Lock. | All of the above plus mandatory passkeys, ID Governance Access Reviews, Entra ID Protection and Microsoft Sentinel. | All of the above plus mandatory security keys, IAM recommendations, Security Command Center and log buckets with a retention lock. | Licence and SIEM costs, and a review process someone has to run every quarter; in return, audit stops being a manual search. |

## Extensions

| Extension | When | On-premises | AWS | Azure | Google Cloud | Cost impact |
|---|---|---|---|---|---|---|
| **Approval-based temporary access** | When nobody should hold write permissions in production outside a change or an incident. | Temporary groups + OpenBao TTLs | TEAM or partner with Identity Center | Entra PIM with approval | Privileged Access Manager | medium |
| **Phishing-resistant MFA** | Always for administrators; for everyone once there is sensitive data. | Keycloak WebAuthn / passkeys | FIDO2 at the IdP or Identity Center | Passkeys (FIDO2) in Entra ID | Security keys / passkeys | low |
| **Passwordless database credentials** | When applications currently keep a database username and password in a secret. | OpenBao database engine | IAM authentication on Aurora | Entra auth on PostgreSQL | IAM authentication on Cloud SQL | low |
| **Identity for machines outside the cloud** | Servers in the data centre or another cloud that use static keys to call the cloud today. | SPIRE agents on the VMs | IAM Roles Anywhere | Azure Arc-enabled servers | Workload Identity Fed. with X.509 | low |
| **Identity abuse detection** | When you need to hear about an impossible-travel sign-in or a role used from an odd IP without reading logs by hand. | Wazuh rules + SIEM | Amazon GuardDuty | Entra ID Protection | Security Command Center | medium |
| **Unused permission review** | When roles grow by accretion and nobody knows which permissions are still needed. | Keycloak group report | IAM Access Analyzer | Access Reviews (ID Governance) | IAM recommendations | low |

## How to save

- Centralise human access in IAM Identity Center, Entra ID or Cloud Identity and remove IAM users and local accounts: SSO is not billed separately and every local user is one more secret to rotate.
- Assign Entra ID P2 or ID Governance licences only to people with eligible PIM roles or who approve them, not to the whole workforce.
- Use workload identity against the target service (IAM database authentication, managed identity to Storage) instead of storing secrets: Secrets Manager and Secret Manager bill per secret and per access, Key Vault per operation.
- Cache secrets in the application or with the OpenBao agent instead of reading them on every request; per-call cost and latency drop together.
- Enable only the CloudTrail data events and Cloud Audit Logs Data Access logs you will actually look at (state buckets, secrets, sensitive data); turning them on for everything multiplies the volume.
- Move old audit logs to cold storage (S3 Glacier, Blob Storage archive tier, Cloud Storage Archive class) and keep only the investigation window in the SIEM.

## When you need it

When someone finds an access key in a `.env` file, in a GitHub secret nobody remembers creating or on a former employee's laptop. Long-lived keys do not expire, do not say who is using them and usually carry more permissions than needed. This case replaces all of them with three flows using credentials that last minutes or hours: people through SSO with MFA, pipelines through OIDC federation and workloads through the platform's own identity.

It is also the piece that makes every other case safe: if the identity that deploys can grant itself more permissions, any change merged to `main` can make itself administrator.

## Scenarios

- **Startup with one account and one repository.** Start with what removes the most risk: SSO with MFA for the team and OIDC for GitHub Actions. One plan role and one apply role are enough; temporary access can wait while there are three administrators who know each other.
- **Company with several teams and separate production.** Each environment lives in its own account, subscription or project, with its own pair of CI identities. Production permissions become eligible (PIM, Privileged Access Manager or TEAM on AWS) and the SOC receives the audit trail of every environment.
- **Regulated sector with data in the EU.** Mandatory phishing-resistant MFA, quarterly access reviews, logs with immutable retention and an emergency account that is tested and documented. The auditor will want to see who approved each elevation.
- **Customer who requires on-premises.** Keycloak, OpenBao and SPIRE cover the same three flows. OpenBao validates the GitHub Actions OIDC token just as AWS would, as long as it can reach the issuer's public keys.
- **Workloads outside the cloud calling the cloud.** Data centre servers that upload files to S3 or Blob Storage stop using keys with IAM Roles Anywhere, Azure Arc or Workload Identity Federation with X.509 certificates.

## How it fits together

The diagram has three rows, one per identity type, and they all end at the same resources and the same audit trail.

1. **People.** The user signs in to the IdP with MFA. The IdP grants read access by group and, when they need to write to production, they request a temporary elevation: an eligible permission activated with a justification (and approval, if policy requires it) that expires on its own.
2. **CI.** The GitHub Actions job asks GitHub for a signed OIDC token that describes repository, branch, event, environment and workflow. Federation validates it against its conditions and returns credentials for the matching identity: **plan**, read-only, for pull requests; **apply**, only for the protected branch and the environment with reviewers. The apply identity has a boundary (permissions boundary, RBAC conditions or a separate project) that prevents it from changing the CI identities, its own trust and the protection of the state storage. A person creates those identities with a separate bootstrap stack.
3. **Workloads.** The pod, function or VM gets a token from the platform (projected service account, managed identity, metadata server) and exchanges it for cloud credentials or for a secret from the secret store. No bootstrap secret travels in the image.

Every access to resources, allowed or denied, ends up in the central audit log, out of reach of the people who administer the workloads.

## Deployment: Docker, Kubernetes or serverless

Workload identity is what changes most depending on where things run:

- **Docker Compose on one host.** No platform issues a per-container identity. The usual answer is an OpenBao agent (or a SPIRE agent with the Docker workload attestor) on the host that authenticates once and writes secrets to a `tmpfs` volume the container mounts read-only. The host is the root of trust: if it is compromised, all its containers fall with it.
- **Kubernetes on-premises (k3s, RKE2).** Service accounts with projected tokens are the identity. OpenBao validates them with its `kubernetes` auth method, or SPIRE issues an SVID per pod. External Secrets Operator or the OpenBao injector deliver secrets to the pod, and cert-manager issues internal certificates.
- **Cloud without Kubernetes.** The simplest option: the ECS task role, the Container Apps managed identity, the Cloud Run service account or the Lambda execution role already are workload identity. Just give each service its own identity and do not reuse the platform's (the ECS execution role is not the task role).
- **Managed Kubernetes.** EKS Pod Identity, AKS Workload Identity and Workload Identity Federation for GKE bind a Kubernetes service account to cloud permissions. EKS on Fargate still needs IRSA.

| Option | Workload identity | Operations | When |
|---|---|---|---|
| Compose on one host | OpenBao or SPIRE agent on the host | Medium | On-premises product or a single server |
| Self-managed Kubernetes | Service accounts + OpenBao or SPIRE | High | Many services outside the cloud |
| PaaS / functions | Built into the service | Low | Default choice in the cloud |
| Managed Kubernetes | Pod Identity / Workload Identity | Medium | You already run EKS, AKS or GKE |

## Key decisions

- **One CI identity or two.** Splitting plan and apply costs little and changes a lot: a malicious pull request can edit the workflow, so the only thing that makes it harmless is that the plan identity can only read. Apply relies on the branch and environment being protected with reviewers.
- **Which claims to check.** Checking only `aud` lets any GitHub repository in. The minimum is `sub` with repository and branch or environment; better to add the immutable repository and organisation IDs (they survive a rename and stop someone recreating a repository with the same name) and the workflow file.
- **Temporary elevation or standing privileges.** Elevation shrinks the window in which a stolen session is useful, but adds friction. Use short durations, approval only for the most critical roles and a fast path for incidents.
- **Dynamic secrets or rotation.** A dynamic secret is created per request and expires on its own; scheduled rotation leaves the secret valid for weeks. If the database supports identity-based authentication, you do not need a secret at all.
- **Emergency account.** Two cloud-only identities, outside federation, with a FIDO2 key kept in a safe, excluded only from the policies that depend on the IdP and with an alert on every sign-in. Test them every few months.

## Common pitfalls

- Trusting the OIDC provider with no condition on the repository, or with wildcards such as `repo:org/*`.
- Giving the apply identity unrestricted administrator permissions: it can create a new role with more privileges and assume it.
- Using `pull_request_target` with a checkout of the pull request's code: it runs someone else's code with the base branch's secrets and permissions.
- Keeping old keys "just in case" after moving to OIDC.
- An emergency account that depends on the same IdP or the same Conditional Access that fails during the emergency.
- Not enabling or reviewing data access logs on sensitive resources (Terraform state, secrets): management audit does not tell you who read the state.

## Notes by platform

### On-premises

Keycloak is the IdP with MFA, groups map to Kubernetes RBAC, OpenBao accepts GitHub Actions OIDC tokens and issues dynamic secrets, SPIFFE/SPIRE gives workloads an identity and Wazuh centralises the audit trail.

- OpenBao (the open fork of Vault) validates the GitHub token with its `jwt` auth method against the `token.actions.githubusercontent.com` issuer; conditions go in `bound_claims` (repository, branch, environment).
- Dynamic secrets (database engine, PKI) expire on their own: a leaked credential stops working in minutes or hours, not months.
- SPIRE issues X.509 or JWT SVIDs per workload; OpenBao can accept JWT-SVIDs to hand out secrets with no bootstrap secret in the container.
- There is no native just-in-time access: approximate it with Keycloak groups granted for a limited time and short-TTL OpenBao credentials.
- The cost is operations: Keycloak and OpenBao in high availability, OpenBao unsealing, SPIRE CA rotation and someone maintaining the policies.

### AWS

IAM Identity Center federates with the corporate IdP and assigns permission sets by group, GitHub Actions assumes IAM roles through the OIDC provider, EKS Pod Identity gives each pod a role and an organisation CloudTrail records everything.

- Permission sets are standing assignments, not temporary access. For time-bound elevation with approval, AWS points to partners integrated with Identity Center or its open-source TEAM solution (Temporary Elevated Access Management).
- The `plan` role trusts only the repository's `pull_request` event (by name and immutable ID) and only reads; the `apply` role requires the protected environment, the `main` branch and the workflow file (`job_workflow_ref`), and carries a permissions boundary that stops it from touching the CI roles, the OIDC provider and the state bucket.
- EKS Pod Identity needs no per-cluster OIDC provider and one trust policy serves several clusters; it does not work on Fargate, Windows, Outposts or EKS Anywhere, where IRSA is still the answer.
- Centralised root access management lets you remove root credentials from member accounts; emergency access is left to a few identities with hardware MFA and an alarm on every use.
- Identity Center and IAM roles cost nothing; Secrets Manager bills per secret and per call, and CloudTrail beyond the first copy of management events and for data events.

### Azure

Microsoft Entra ID is the IdP with Conditional Access, Entra PIM makes Azure roles eligible with time-bound activation, GitHub Actions signs in with federated credentials on managed identities and AKS uses Workload Identity with Key Vault.

- PIM requires Microsoft Entra ID P2 or Entra ID Governance licences for the people who elevate or approve; it supports maximum duration, justification, approval and MFA on activation.
- Each federated credential matches one specific `subject` (`repo:org/repo:pull_request`, `repo:org/repo:environment:prod`), so plan and apply are two separate managed identities with different roles.
- The apply identity should not hold unrestricted `Owner` or `User Access Administrator`: if it must assign roles, use `Role Based Access Control Administrator` with conditions that limit which roles it can assign and to whom.
- AKS Workload Identity federates the Kubernetes service account with a managed identity; the pod gets Entra tokens with no mounted secrets.
- The Activity Log is kept for 90 days at no cost; sending it to Log Analytics or Storage for longer retention is billed by ingestion and storage.

### Google Cloud

Cloud Identity (or federation with the corporate IdP) authenticates people, Privileged Access Manager grants temporary roles, Workload Identity Federation exchanges the GitHub token for a service account and GKE gives each pod its own identity.

- Privileged Access Manager works with entitlements at organisation, folder or project level: a grant adds a conditional IAM binding that expires on its own, with optional approval and a record in Cloud Audit Logs.
- The Workload Identity Federation provider must carry an attribute condition on `repository_id` and `repository_owner_id`; without it, any GitHub repository could present a valid token.
- Workload Identity Federation for GKE (formerly GKE Workload Identity) lets you grant roles directly to the Kubernetes service account principal, with no intermediate Google service account.
- To stop apply from widening itself, the CI service accounts live in a separate project where apply has no IAM roles; an IAM deny policy reinforces the boundary.
- Admin Activity logs are free and always on; Data Access logs are off by default (except BigQuery) and billed by volume once enabled.
