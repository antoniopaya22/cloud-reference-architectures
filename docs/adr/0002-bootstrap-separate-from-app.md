---
adr: 0002
status: accepted
date: 2026-11-24
area: identity
---

# Bootstrap stack separate from application stacks

## Context

If the identity that runs `terraform apply` in CI can edit its own role, any change merged to the main branch can
grant itself more permissions, and a compromised workflow can do the same.

## Decision

`architectures/iam-keyless-ci/<platform>` creates the state storage and two CI identities (read-only for plan,
deploy for apply). A person applies it with their own credentials. Application stacks never manage those
identities, and the deploy identity is denied changes to them and to the state storage's protection.

## Consequences

Changing CI permissions is a deliberate, human, reviewed step. Application stacks start with a
`backend.tf` placeholder that points to the storage created by the bootstrap.
