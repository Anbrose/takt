#!/usr/bin/env bash
# 创建/更新 Cloud Scheduler 任务：每 15 分钟调用一次 POST /internal/watch/tick。可重复运行。
#   GCP_PROJECT=my-project WATCH_TICK_TOKEN=... ./scripts/watch-scheduler.sh
# 可选：API_URL（默认 https://api.takt.pigdogie.com.au）、REGION（默认 australia-southeast1）
set -euo pipefail

: "${GCP_PROJECT:?set GCP_PROJECT}"
: "${WATCH_TICK_TOKEN:?set WATCH_TICK_TOKEN}"
API_URL="${API_URL:-https://api.takt.pigdogie.com.au}"
REGION="${REGION:-australia-southeast1}"
JOB="takt-watch-tick"

gc() { gcloud --project "$GCP_PROJECT" "$@"; }

gc services enable cloudscheduler.googleapis.com

ARGS=(
  --location "$REGION"
  --schedule "*/15 * * * *"
  --time-zone "Etc/UTC"
  --uri "$API_URL/internal/watch/tick"
  --http-method POST
  --attempt-deadline 300s
)

# create 用 --headers，update 用 --update-headers
gc scheduler jobs create http "$JOB" "${ARGS[@]}" --headers "x-watch-token=$WATCH_TICK_TOKEN" \
  || gc scheduler jobs update http "$JOB" "${ARGS[@]}" --update-headers "x-watch-token=$WATCH_TICK_TOKEN"

echo "JOB=$JOB"
