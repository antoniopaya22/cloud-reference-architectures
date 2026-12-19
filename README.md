# Cloud reference architectures

Compare the same design decision across **AWS**, **Azure**, **Google Cloud** and **on-premises** with open source.
There are 32 cases. Ten have Terraform for the three clouds; check which ones, and how they were tested, before
you copy anything.

Start from a question:

- **Reviewing a deployment pipeline?** [Which identity should be allowed to apply a change?](https://antoniopaya22.github.io/en/architecture/iam-keyless-ci/)
- **Designing an AI assistant?** [What happens when a document permission changes?](https://antoniopaya22.github.io/en/architecture/ai-rag/)
- **Shipping to a disconnected site?** [What must travel with an offline upgrade?](https://antoniopaya22.github.io/en/architecture/airgapped-onprem/)

[Compare all designs](https://antoniopaya22.github.io/en/architecture/) ·
[Check implementation status](architectures/README.md) ·
[Read the testing conventions](docs/conventions.md) ·
[Choose Docker, Kubernetes or serverless](docs/guides/deployment-models.md) ·
[Scaling building blocks](docs/guides/scaling-building-blocks.md) ·
[Cutting cloud costs](docs/guides/cost-optimization.md)

> **What "validated" means here.** Terraform checks run offline with mock providers. A *validated* stack has passed
> those checks; it has not necessarily been applied to a real account. Each case says whether a live deployment
> exists. See [How the code is checked](#how-the-code-is-checked).

If you deploy with CI, start with [architectures/iam-keyless-ci](architectures/iam-keyless-ci/): it creates the state
storage and the keyless CI identities the other stacks expect.

## What a case contains

```
architectures/<case>/
├── README.md            problem, diagram, requirements, services by platform, options by cost,
│                        extensions, savings, scenarios, Docker/Kubernetes/serverless deployment, pitfalls
├── aws/ azure/ gcp/     stack/ (the case as one module, with offline tests) + environments/{dev,prod}
└── onprem/              docker compose for a single host and/or Kubernetes manifests
```

Copy one platform folder and you have a working starting point: provider pins, backend, tags, names, least-privilege
identities, encryption and the tests that check them.

## How the code is checked

Every platform folder passes, in CI, on every change:

| Gate | Tool |
|---|---|
| Formatting | `terraform fmt -check` |
| Syntax and types | `terraform validate` on the stack and on every environment root |
| Behaviour | `terraform test` with mock providers: names, encryption, recovery, limits, exposure, input validation |
| Lint | `tflint` with the AWS, Azure and Google rulesets |
| Security | `checkov`; accepted findings are skipped inline with the reason |
| Secrets | `gitleaks` |

Run the same gates locally:

```bash
scripts/check.sh architectures/serverless-api/aws
```

These checks run without cloud credentials, so they cannot catch everything a real `apply` would (quotas,
region availability, eventual consistency). Stacks are labelled **validated** until they have been applied end to
end; see [ADR 0003](docs/adr/0003-offline-tests-with-mock-providers.md).

[Read a Serverless API mock test without a cloud account](docs/start-here.md) for a concrete example.

## Principles

- **No static credentials.** CI federates through OIDC; workloads use their platform identity.
- **Secrets never reach the state file.** Ephemeral resources and write-only arguments.
- **One identity per component, only the permissions it uses.**
- **Private by default.** Only the entry point is public.
- **No registry modules.** Every resource is in the repository, readable and reviewable
  ([ADR 0001](docs/adr/0001-own-modules-no-registry.md)).
- **Bootstrap separate from application stacks**, so CI cannot widen its own permissions
  ([ADR 0002](docs/adr/0002-bootstrap-separate-from-app.md)).

## Status

See the [catalogue](architectures/README.md) for what is implemented on each platform. Cases marked as design
only have their write-up and services mapped; their Terraform is on the way.

## License

[MIT](LICENSE). Reference material: review it and adapt it to your threat model and compliance needs before using
it for real workloads.

Maintained by [Antonio Payá González](https://antoniopaya22.github.io).
