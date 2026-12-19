#!/bin/bash
# Daily pgBackRest backup of the Mastodon DB to R2 (trpgcloud-db-backup), run from cron.
# Full on Sundays (UTC), differential otherwise. Status goes to backup.log and backup.status.
set -uo pipefail
cd "$(dirname "$0")"
exec 9>/tmp/mastodon-backup.lock
flock -n 9 || { echo "$(date -u +%FT%TZ) skipped: another backup is running" >> backup.log; exit 0; }
type=diff; [ "$(date -u +%u)" = 7 ] && type=full; [ "${1:-}" = full ] && type=full
start=$(date +%s)
if out=$(docker compose exec -T -u postgres db pgbackrest --type="$type" backup 2>&1); then
  msg="ok $type $(( $(date +%s) - start ))s"
else
  msg="FAILED $type $(( $(date +%s) - start ))s: $(echo "$out" | grep -m1 ERROR)"
fi
echo "$(date -u +%FT%TZ) $msg" | tee -a backup.log > backup.status
