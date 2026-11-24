# Runs offline: `terraform test` in stack/ needs no GCP project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { project = "acme-ci-bootstrap" }
  }
  mock_data "google_storage_project_service_account" {
    defaults = { email_address = "service-000000000000@gs-project-accounts.iam.gserviceaccount.com" }
  }
  mock_resource "google_iam_workload_identity_pool" {
    defaults = { name = "projects/000000000000/locations/global/workloadIdentityPools/acme-ci-github" }
  }
  mock_resource "google_service_account" {
    defaults = {
      email  = "acme-ci-x@acme-ci-bootstrap.iam.gserviceaccount.com"
      member = "serviceAccount:acme-ci-x@acme-ci-bootstrap.iam.gserviceaccount.com"
      name   = "projects/acme-ci-bootstrap/serviceAccounts/acme-ci-x@acme-ci-bootstrap.iam.gserviceaccount.com"
    }
  }
}

variables {
  project              = "acme"
  github_owner         = "acme"
  github_repository    = "infra"
  github_owner_id      = "1000001"
  github_repository_id = "2000002"
  workload_project_ids = ["acme-prod-123"]
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_service_account.plan.account_id == "acme-ci-plan" && google_service_account.apply.account_id == "acme-ci-apply"
    error_message = "CI service accounts must be <project>-ci-plan and <project>-ci-apply"
  }
  assert {
    condition     = can(regex("^acme-tfstate-[0-9a-f]{6}$", google_storage_bucket.state.name))
    error_message = "state bucket must be <project>-tfstate-<suffix>"
  }
}

run "federation_is_bound_to_repository_event_branch_and_workflow" {
  command = plan

  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "assertion.repository_id == '2000002'") && strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "assertion.repository_owner_id == '1000001'")
    error_message = "provider must accept only tokens of this repository and owner (immutable IDs)"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.github.attribute_condition, "attribute.ci_role != 'none'")
    error_message = "provider must refuse tokens that map to no CI role"
  }
  assert {
    condition     = google_iam_workload_identity_pool_provider.github.oidc[0].issuer_uri == "https://token.actions.githubusercontent.com"
    error_message = "provider must trust GitHub's issuer"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.github.attribute_mapping["attribute.ci_role"], "assertion.sub == 'repo:acme@1000001/infra@2000002:pull_request' && assertion.job_workflow_ref.startsWith('acme/infra/.github/workflows/plan.yml@refs/pull/')) ? 'plan'")
    error_message = "plan role must require a pull request and the plan workflow"
  }
  assert {
    condition     = strcontains(google_iam_workload_identity_pool_provider.github.attribute_mapping["attribute.ci_role"], "assertion.sub == 'repo:acme@1000001/infra@2000002:environment:production' && assertion.ref == 'refs/heads/main' && assertion.job_workflow_ref == 'acme/infra/.github/workflows/apply.yml@refs/heads/main') ? 'apply'")
    error_message = "apply role must require the environment, main and the apply workflow on main"
  }
}

run "service_accounts_bound_to_their_role_only" {
  command = apply

  assert {
    condition     = google_service_account_iam_member.plan_wif.member == "principalSet://iam.googleapis.com/projects/000000000000/locations/global/workloadIdentityPools/acme-ci-github/attribute.ci_role/plan"
    error_message = "plan service account must be usable only by tokens mapped to ci_role=plan"
  }
  assert {
    condition     = google_service_account_iam_member.apply_wif.member == "principalSet://iam.googleapis.com/projects/000000000000/locations/global/workloadIdentityPools/acme-ci-github/attribute.ci_role/apply"
    error_message = "apply service account must be usable only by tokens mapped to ci_role=apply"
  }
  assert {
    condition     = keys(google_project_iam_member.plan) == ["acme-prod-123/roles/viewer"] && keys(google_project_iam_member.apply) == ["acme-prod-123/roles/editor"]
    error_message = "roles must be granted in the workload projects only"
  }
}

run "state_access_is_scoped" {
  command = plan

  assert {
    condition     = google_storage_bucket_iam_member.plan_read.role == "roles/storage.objectViewer"
    error_message = "plan must read state"
  }
  assert {
    condition     = startswith(google_storage_bucket_iam_member.plan_lock.condition[0].expression, "resource.name.endsWith('.tflock')")
    error_message = "plan may write lock files only"
  }
  assert {
    condition     = google_storage_bucket_iam_member.apply_state.condition[0].expression == "!resource.name.startsWith('projects/_/buckets/${google_storage_bucket.state.name}/objects/acme/iam-keyless-ci/')"
    error_message = "apply must not write the bootstrap state"
  }
}

run "state_bucket_is_hardened" {
  command = plan

  assert {
    condition     = google_storage_bucket.state.versioning[0].enabled && google_storage_bucket.state.uniform_bucket_level_access
    error_message = "state bucket must be versioned with uniform access"
  }
  assert {
    condition     = google_storage_bucket.state.public_access_prevention == "enforced"
    error_message = "public access must be prevented"
  }
  assert {
    condition     = google_storage_bucket.state.deletion_policy == "PREVENT"
    error_message = "state bucket must be protected from terraform destroy"
  }
  assert {
    condition     = length(google_storage_bucket.state.encryption) == 0 && length(google_iam_deny_policy.protect_bootstrap) == 0
    error_message = "CMEK and the deny policy are opt-in"
  }
}

run "cmek_and_deny_policy_when_requested" {
  command = apply

  variables {
    kms_key_name       = "projects/acme-kms/locations/europe/keyRings/state/cryptoKeys/tfstate"
    enable_deny_policy = true
  }

  assert {
    condition     = google_storage_bucket.state.encryption[0].default_kms_key_name == "projects/acme-kms/locations/europe/keyRings/state/cryptoKeys/tfstate"
    error_message = "bucket must use the given key"
  }
  assert {
    condition     = google_kms_crypto_key_iam_member.gcs_state[0].member == "serviceAccount:service-000000000000@gs-project-accounts.iam.gserviceaccount.com"
    error_message = "the Cloud Storage service agent must be able to use the key"
  }
  assert {
    condition     = google_iam_deny_policy.protect_bootstrap[0].parent == "cloudresourcemanager.googleapis.com%2Fprojects%2Facme-ci-bootstrap"
    error_message = "deny policy must be attached to the bootstrap project"
  }
  assert {
    condition     = contains(google_iam_deny_policy.protect_bootstrap[0].rules[0].deny_rule[0].denied_permissions, "iam.googleapis.com/workloadIdentityPoolProviders.update")
    error_message = "deny policy must protect the workload identity provider"
  }
}

run "warns_when_workloads_share_the_bootstrap_project" {
  command = plan

  variables {
    workload_project_ids = ["acme-ci-bootstrap"]
  }

  expect_failures = [check.workload_projects_exclude_bootstrap]
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    github_owner_id = "acme"
    apply_roles     = ["roles/owner"]
  }

  expect_failures = [var.github_owner_id, var.apply_roles]
}
