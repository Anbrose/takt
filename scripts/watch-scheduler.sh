#!/usr/bin/env bash
# 创建/更新 Cloud Scheduler 任务：每 15 分钟调用一次 POST /internal/watch/tick。可重复运行。
#   GCP_PROJECT=my-project WATCH_TICK_TOKEN=... API_URL=https://<service>-<hash>.a.run.app ./scripts/watch-scheduler.sh
# API_URL 必填：用 Cloud Run 的 run.app 地址，不要用自定义域名（Firebase Hosting 转发有 60 s 上限）。
# 可选：REGION（默认 australia-southeast1）
set -euo pipefail

: "${GCP_PROJECT:?set GCP_PROJECT}"
: "${WATCH_TICK_TOKEN:?set WATCH_TICK_TOKEN}"
# Cloud Run run.app URL (not the Firebase Hosting custom domain, which cuts requests at 60 s).
: "${API_URL:?set API_URL to the Cloud Run run.app URL}"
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
  --attempt-deadline 60s
)

# create 用 --headers，update 用 --update-headers
gc scheduler jobs create http "$JOB" "${ARGS[@]}" --headers "x-watch-token=$WATCH_TICK_TOKEN" \
  || gc scheduler jobs update http "$JOB" "${ARGS[@]}" --update-headers "x-watch-token=$WATCH_TICK_TOKEN"

echo "JOB=$JOB"
