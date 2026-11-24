# Organization policies (v2 API, google_org_policy_policy) set at the organization and inherited by every
# folder and project. Override one for a folder or project with another google_org_policy_policy whose
# parent is that folder or project.

locals {
  enforced_constraints = {
    "iam.disableServiceAccountKeyCreation" = "No downloadable service account keys: use Workload Identity Federation or impersonation."
    "compute.requireOsLogin"               = "SSH access to VMs goes through IAM (OS Login), not metadata keys."
    "storage.uniformBucketLevelAccess"     = "Buckets use IAM only, no object ACLs."
    "storage.publicAccessPrevention"       = "Buckets can never be made public."
  }
}

resource "google_org_policy_policy" "enforced" {
  for_each = local.enforced_constraints

  name   = "${local.org}/policies/${each.key}"
  parent = local.org

  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# VMs cannot get external IP addresses; egress goes through Cloud NAT, ingress through load balancers.
resource "google_org_policy_policy" "vm_external_ip" {
  name   = "${local.org}/policies/compute.vmExternalIpAccess"
  parent = local.org

  spec {
    rules {
      deny_all = "TRUE"
    }
  }
}

resource "google_org_policy_policy" "resource_locations" {
  name   = "${local.org}/policies/gcp.resourceLocations"
  parent = local.org

  spec {
    rules {
      values {
        allowed_values = var.allowed_locations
      }
    }
  }
}

# Domain-restricted sharing: IAM roles can only be granted to identities of these directories.
# Applied after the log sink's writer identity has its role, so the binding below is not refused.
resource "google_org_policy_policy" "allowed_member_domains" {
  name   = "${local.org}/policies/iam.allowedPolicyMemberDomains"
  parent = local.org

  spec {
    rules {
      values {
        allowed_values = var.allowed_customer_ids
      }
    }
  }

  depends_on = [google_project_iam_member.sink_writer, google_folder_iam_member.groups]
}
