# People get access through groups bound on folders, so a project inherits access from where it sits.
locals {
  folder_bindings = merge([
    for label, b in var.folder_iam : {
      for r in b.roles : "${label}/${r}" => { folder = b.folder, group = b.group, role = r }
    }
  ]...)
}

resource "google_folder_iam_member" "groups" {
  for_each = local.folder_bindings

  folder = google_folder.this[each.value.folder].name
  role   = each.value.role
  member = "group:${each.value.group}"
}
