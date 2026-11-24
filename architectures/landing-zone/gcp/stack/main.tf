locals {
  name        = "${var.project}-${var.environment}"
  org         = "organizations/${var.org_id}"
  folder_keys = ["bootstrap", "common", "production", "non-production", "sandbox"]
}
