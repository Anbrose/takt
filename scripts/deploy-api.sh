#!/usr/bin/env bash
# Deploys apps/api to Cloud Run (built from ./Dockerfile by Cloud Build).
# First run: creates the two secrets and grants Cloud Run access to them.
#
#   GCP_PROJECT=my-project ./scripts/deploy-api.sh
#
# Env: GCP_PROJECT (required), REGION (default australia-southeast1, next to the Neon project in Sydney),
#      DATABASE_URL / API_TOKEN (only read when the secret doesn't exist yet).
set -euo pipefail
cd "$(dirname "$0")/.."

: "${GCP_PROJECT:?set GCP_PROJECT}"
REGION="${REGION:-australia-southeast1}"
SERVICE=takt-api
gc() { gcloud --project "$GCP_PROJECT" "$@"; }

gc services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com \
  secretmanager.googleapis.com >/dev/null

ensure_secret() { # name, value-or-empty, prompt
  if gc secrets describe "$1" >/dev/null 2>&1; then return; fi
  local value="$2"
  if [[ -z "$value" ]]; then read -rsp "$3: " value; echo; fi
  printf '%s' "$value" | gc secrets create "$1" --data-file=- --replication-policy=automatic >/dev/null
  echo "created secret $1"
}
ensure_secret takt-database-url "${DATABASE_URL:-}" "Neon pooled connection string (postgresql://…?sslmode=verify-full)"
if ! gc secrets describe takt-api-token >/dev/null 2>&1; then
  API_TOKEN="${API_TOKEN:-$(openssl rand -hex 24)}"
  ensure_secret takt-api-token "$API_TOKEN" ""
  echo "API_TOKEN (put it in the iOS build setting TAKT_API_TOKEN): $API_TOKEN"
fi

# Cloud Run runs as the default compute service account unless told otherwise.
NUMBER=$(gc projects describe "$GCP_PROJECT" --format='value(projectNumber)')
SA="$NUMBER-compute@developer.gserviceaccount.com"
for s in takt-database-url takt-api-token; do
  gc secrets add-iam-policy-binding "$s" --member "serviceAccount:$SA" \
    --role roles/secretmanager.secretAccessor >/dev/null
done

# --update-secrets / no env flags: keeps the other env vars and secrets already on the service
# (Brave, WeatherKit, Vertex, WATCH_TICK_TOKEN …); --set-secrets would wipe them.
# max-instances 1: stays inside the free tier and keeps start-up migrations from racing.
gc run deploy "$SERVICE" \
  --source . \
  --region "$REGION" \
  --allow-unauthenticated \
  --min-instances 0 \
  --max-instances 1 \
  --cpu 1 --memory 512Mi \
  --update-secrets DATABASE_URL=takt-database-url:latest,API_TOKEN=takt-api-token:latest

URL=$(gc run services describe "$SERVICE" --region "$REGION" --format='value(status.url)')
echo "deployed: $URL"
curl -fsS "$URL/health" && echo
