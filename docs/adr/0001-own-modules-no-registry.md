---
adr: 0001
status: accepted
date: 2026-11-24
area: terraform
---

# Write every resource; no registry modules

## Context

The repository exists to be read, copied and adapted. Registry modules hide most resources behind dozens of
inputs, change between versions and make the reader learn a second API on top of the provider's.

## Decision

Stacks use provider resources directly. Building blocks shared by several cases live in `modules/<platform>/`
inside this repository.

## Consequences

More lines of HCL per stack, but every resource, argument and default is visible and reviewable, and copying a
platform folder into another repository has no external dependency other than the providers.
