---
adr: 0003
status: accepted
date: 2026-11-24
area: quality
---

# Test stacks offline with mock providers

## Context

Applying every stack to real accounts on each change would need credentials in CI, cost money and take hours.
`terraform validate` alone only checks syntax and types.

## Decision

Each `stack/` has `tests/*.tftest.hcl` that run `terraform test` with `mock_provider` blocks. Tests assert the
properties that matter (names, encryption, recovery, limits, network exposure, input validation). Static
analysis (tflint, checkov) runs alongside.

## Consequences

Tests run in seconds with no credentials. They cannot catch errors only the cloud API reports (quotas, invalid
combinations, eventual consistency), so stacks are labelled `validated` until someone applies them end to end
and changes the label to `deployed`.
