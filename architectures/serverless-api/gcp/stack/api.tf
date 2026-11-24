# The function's Cloud Run service is the public entry point (no API Gateway, see README).
# Anyone may invoke it, like the AWS sample; add authentication before real data.
resource "google_cloud_run_v2_service_iam_member" "public" {
  name     = google_cloudfunctions2_function.api.name
  location = google_cloudfunctions2_function.api.location
  role     = "roles/run.invoker"
  member   = "allUsers"
}
