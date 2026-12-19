#!/bin/bash
# Deploy a Mastodon image tag on this host.
#
#   ./deploy.sh <image-tag>          e.g. ./deploy.sh sha-38ff50b
#
# Also the forced command of the GitHub Actions deploy key: there the tag
# arrives in SSH_ORIGINAL_COMMAND and nothing else can be run with that key.
#
# Steps: pull -> pgBackRest diff backup -> pre-deployment migrations ->
# switch web/streaming/sidekiq -> post-deployment migrations -> smoke test.
# If the switch or anything after it fails, the previous tag is restored.
# Database migrations are never rolled back automatically: restore from the
# backup taken in step 2 if that is ever needed.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

TAG="${1:-${SSH_ORIGINAL_COMMAND:-}}"
TAG="${TAG//[[:space:]]/}"
if [[ ! "$TAG" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
  echo "usage: deploy.sh <image-tag>  (got: '${TAG:0:80}')" >&2
  exit 2
fi

exec 9>/tmp/mastodon-deploy.lock
flock -n 9 || { echo "another deploy is already running" >&2; exit 3; }
exec > >(tee -a deploy.log) 2>&1

SITE_HOST=${SITE_HOST:-trpg.cloud}
APP_SERVICES=(web streaming sidekiq)
OLD=$(sed -n 's/^MASTODON_TAG=//p' .env | tr -d '\r')
[ -n "$OLD" ] || { echo "MASTODON_TAG missing from .env" >&2; exit 4; }

log() { echo "[$(date -u +%FT%TZ)] $*"; }
set_tag() { sed -i "s/^MASTODON_TAG=.*/MASTODON_TAG=$1/" .env; }
compose_new() { MASTODON_TAG="$TAG" docker compose "$@"; }

wait_healthy() {
  local svc cid st
  for svc in web streaming; do
    cid=$(docker compose ps -q "$svc")
    for _ in $(seq 1 90); do
      st=$(docker inspect -f '{{.State.Health.Status}}' "$cid" 2>/dev/null || echo missing)
      [ "$st" = healthy ] && break
      sleep 2
    done
    [ "$st" = healthy ] || { log "$svc is $st"; return 1; }
  done
  [ "$(docker inspect -f '{{.State.Running}}' "$(docker compose ps -q sidekiq)")" = true ] \
    || { log "sidekiq is not running"; return 1; }
}

smoke() {
  curl -fsS -o /dev/null localhost:3000/health || return 1
  curl -fsS localhost:4000/api/v1/streaming/health >/dev/null || return 1
  local v
  v=$(curl -fsS -H "Host: $SITE_HOST" -H 'X-Forwarded-Proto: https' localhost:3000/api/v2/instance \
      | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])') || return 1
  log "instance reports version $v"
}

rollback() {
  trap - ERR
  log "FAILED, rolling back web/streaming/sidekiq to $OLD"
  set_tag "$OLD"
  docker compose up -d "${APP_SERVICES[@]}" || true
  wait_healthy && smoke && log "rollback to $OLD done" || log "ROLLBACK ALSO UNHEALTHY, check by hand"
  log "note: migrations already applied by $TAG are not reverted"
  exit 1
}

log "deploy $OLD -> $TAG"

log "1/6 pull images"
compose_new pull -q "${APP_SERVICES[@]}"

log "2/6 pgBackRest diff backup (restore point before migrations)"
(
  flock -w 3600 8 || { echo "backup lock busy"; exit 1; }
  docker compose exec -T -u postgres db pgbackrest --type=diff backup
) 8>/tmp/mastodon-backup.lock
docker compose exec -T -u postgres db pgbackrest info | grep -E "backup: " | tail -1

log "3/6 pre-deployment migrations"
compose_new run --rm --no-deps -e SKIP_POST_DEPLOYMENT_MIGRATIONS=true web bundle exec rails db:migrate

log "4/6 switch services to $TAG"
set_tag "$TAG"
trap rollback ERR
docker compose up -d "${APP_SERVICES[@]}"
wait_healthy

log "5/6 post-deployment migrations"
docker compose exec -T web bundle exec rails db:migrate

log "6/6 smoke test"
smoke
trap - ERR

docker image prune -f >/dev/null || true
log "deploy $OLD -> $TAG done"
