# PostgreSQL 17 with pgBackRest for WAL archiving and backups to R2 (bucket trpgcloud-db-backup).
FROM postgres:17.12-trixie
RUN apt-get update \
 && apt-get install -y --no-install-recommends pgbackrest ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && install -d -o postgres -g postgres -m 750 /var/spool/pgbackrest /var/log/pgbackrest
