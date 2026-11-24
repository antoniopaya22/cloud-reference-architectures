# An application secret (e.g. the key that signs session cookies). It is generated ephemerally
# and written with a write-only argument: it never reaches the plan or the state file.
resource "google_secret_manager_secret" "app" {
  secret_id = "${local.name}-app-secret-key"

  replication {
    auto {}
  }
}

ephemeral "random_password" "app" {
  length  = 48
  special = false
}

resource "google_secret_manager_secret_version" "app" {
  secret                 = google_secret_manager_secret.app.id
  secret_data_wo         = ephemeral.random_password.app.result
  secret_data_wo_version = "1" # bump to store a newly generated value (rotation)
}
