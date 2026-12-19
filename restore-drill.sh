#!/bin/bash
# Restore drill: restore latest pgBackRest backup from R2 into /srv/restore-test and start a throwaway PG on it.
set -uo pipefail
cd ~/mastodon && set -a && . ./.env && set +a
D=/srv/restore-test
docker rm -f pg-restore-test >/dev/null 2>&1
docker run --rm -v /srv:/srv alpine sh -c "rm -rf $D && mkdir -p $D/data $D/wal && chown -R 999:999 $D && chmod 700 $D/data"
ENV=(-e PGBACKREST_STANZA=mastodon -e PGBACKREST_REPO1_TYPE=s3 -e PGBACKREST_REPO1_S3_ENDPOINT=$R2_ENDPOINT -e PGBACKREST_REPO1_S3_BUCKET=trpgcloud-db-backup
     -e PGBACKREST_REPO1_S3_REGION=auto -e PGBACKREST_REPO1_S3_URI_STYLE=path -e PGBACKREST_REPO1_S3_KEY=$BACKUP_R2_ACCESS_KEY_ID
     -e PGBACKREST_REPO1_S3_KEY_SECRET=$BACKUP_R2_SECRET_ACCESS_KEY -e PGBACKREST_REPO1_PATH=/pgbackrest -e PGBACKREST_REPO1_CIPHER_TYPE=aes-256-cbc
     -e PGBACKREST_REPO1_CIPHER_PASS=$PGBACKREST_CIPHER_PASS -e PGBACKREST_PROCESS_MAX=2 -e PGBACKREST_LOG_LEVEL_FILE=off
     -e PGBACKREST_PG1_PATH=$D/data)
s=$(date +%s)
docker run --rm -u postgres -v $D:$D "${ENV[@]}" mastodon-postgres:17 pgbackrest restore --link-map=pg_wal=$D/wal/pg_wal 2>&1 | tail -2
echo "restore_secs=$(( $(date +%s)-s ))"
ls -la $D/data/pg_wal 2>/dev/null | head -1 || docker run --rm -v $D:$D alpine ls -la $D/data/pg_wal | head -1
s=$(date +%s)
docker run -d --name pg-restore-test -u postgres --entrypoint postgres -v $D:$D "${ENV[@]}" mastodon-postgres:17 -D $D/data -c archive_mode=off -c shared_buffers=128MB -c max_connections=40 -c port=5432 >/dev/null
for i in $(seq 1 300); do
  r=$(docker exec pg-restore-test psql -U mastodon -d postgres -Atc "select pg_is_in_recovery()" 2>/dev/null)
  [ "$r" = f ] && break; sleep 2
done
echo "recovery_secs=$(( $(date +%s)-s )) in_recovery=$r"
docker logs pg-restore-test 2>&1 | grep -E "redo done|consistent recovery|archive recovery complete|ready to accept|FATAL|ERROR" | tail -5 | cut -c1-160
