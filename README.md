# Cloud reference architectures

Recurring architecture problems, each solved four ways: **on-premises** with open source, **AWS**, **Azure** and
**Google Cloud**. Every case has a design write-up and, where marked, Terraform you can copy into your own
repository and adapt.

- **Browse the cases:** [architectures/](architectures/) · interactive version with a platform switcher at
  <https://antoniopaya22.github.io/en/architecture/>
- **Read the rules every stack follows:** [docs/conventions.md](docs/conventions.md)
- **Read the guides first if you are choosing a platform:**
  [Docker, Kubernetes or serverless](docs/guides/deployment-models.md) ·
  [scaling building blocks](docs/guides/scaling-building-blocks.md) ·
  [cutting cloud costs](docs/guides/cost-optimization.md)
- **Start here if you deploy with CI:** [architectures/iam-keyless-ci](architectures/iam-keyless-ci/) creates the
  state storage and the keyless CI identities the other stacks expect.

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
