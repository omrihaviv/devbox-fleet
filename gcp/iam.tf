# The dedicated project IS the security boundary: devbox-admins get
# roles/owner via the bootstrap runbook (NOT Terraform — Terraform runs as a
# member of that group; managing the grant that authorizes itself risks a
# lockout on a bad apply). Terraform manages the EXPLICIT breakglass grants
# so they survive a later narrowing of owner, plus the instance SA.

# Instance identity for every devbox. Grants are telemetry, runtime-bundle
# reads (objectViewer is bucket-scoped in runtime.tf), and Vertex AI
# prediction (below) ONLY — a compromised box cannot see or touch the fleet,
# though it can spend on Vertex models.
resource "google_service_account" "devbox_instance" {
  account_id   = "devbox-instance"
  display_name = "Devbox instance identity (telemetry + runtime bundle reads)"
}

resource "google_project_iam_member" "instance_metric_writer" {
  project = var.gcp_project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.devbox_instance.email}"
}

resource "google_project_iam_member" "instance_log_writer" {
  project = var.gcp_project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.devbox_instance.email}"
}

# ----- Vertex AI prediction for the instance SA -----
# Lets agy (Antigravity CLI) run with AGY_ADC_AUTH=1 on a box without personal
# ADC: it signs in as this SA and bills model calls to the project. Predict
# only, no Vertex resource management; any process on any devbox can use it.

resource "google_project_service" "vertex_ai" {
  project            = var.gcp_project_id
  service            = "aiplatform.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_iam_custom_role" "devbox_vertex_predict" {
  project     = var.gcp_project_id
  role_id     = "devboxVertexPredict"
  title       = "Devbox Vertex prediction"
  description = "Make model requests from devboxes without managing Vertex resources."
  permissions = ["aiplatform.endpoints.predict"]
}

resource "google_project_iam_member" "instance_vertex_predict" {
  project = var.gcp_project_id
  role    = google_project_iam_custom_role.devbox_vertex_predict.name
  member  = "serviceAccount:${google_service_account.devbox_instance.email}"
}

# Created by the retired OpenCode setup; renamed in state, never recreated.
moved {
  from = google_project_service.opencode_vertex[0]
  to   = google_project_service.vertex_ai
}

moved {
  from = google_project_iam_custom_role.opencode_vertex[0]
  to   = google_project_iam_custom_role.devbox_vertex_predict
}

moved {
  from = google_project_iam_member.opencode_vertex[0]
  to   = google_project_iam_member.instance_vertex_predict
}

# ----- Breakglass grant set — explicit, survives owner narrowing -----

resource "google_project_iam_member" "admins_os_admin_login" {
  project = var.gcp_project_id
  role    = "roles/compute.osAdminLogin"
  member  = "group:${var.devbox_admins_group}"
}

resource "google_project_iam_member" "admins_iap_tunnel" {
  project = var.gcp_project_id
  role    = "roles/iap.tunnelResourceAccessor"
  member  = "group:${var.devbox_admins_group}"
}

# OS Login SSH to a VM with an attached SA requires actAs on that SA.
# Without this, `gcloud compute ssh --tunnel-through-iap` fails for
# non-owner admins — the "survives narrowing owner" claim depends on it.
resource "google_service_account_iam_member" "admins_actas_instance_sa" {
  service_account_id = google_service_account.devbox_instance.name
  role               = "roles/iam.serviceAccountUser"
  member             = "group:${var.devbox_admins_group}"
}

# OS Login project-wide: IAM (not metadata SSH keys) governs the breakglass
# path; per-instance opt-outs are impossible by omission.
resource "google_compute_project_metadata_item" "enable_oslogin" {
  key   = "enable-oslogin"
  value = "TRUE"
}
