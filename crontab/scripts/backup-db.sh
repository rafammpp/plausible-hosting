#!/bin/bash
set -Eeo pipefail
trap 'status=$?; echo "ERROR: Database backup failed (exit status $status)." >&2' ERR

exec 9>>/locks/operation.lock
if ! flock -n 9; then
    echo "Cannot acquire the operation lock; another operation may be in progress." >&2
    exit 1
fi

source /run/secrets/plausible-conf;

if [ -z "$R2_BUCKET" ]; then
    echo "R2_BUCKET is not set";
    exit 1;
fi

if [ -z "$R2_ENDPOINT" ]; then
    echo "R2_ENDPOINT is not set";
    exit 1;
fi

# first positional parameter is optional and can be the R2 folder name
if [ -n "${1:-}" ]; then
    export BACKUP_TO_SERVER_NAME=$1;
fi

if [ -z "$BACKUP_TO_SERVER_NAME" ]; then
    echo "BACKUP_TO_SERVER_NAME is not set";
    exit 1;
fi

export PGUSER=postgres
export PGPASSWORD=postgres

mkdir -p /backup/postgres;
mkdir -p /backup/clickhouse;
mkdir -p /backup/logs;

chmod -R 777 /backup;
echo "Backup started at $(date +%Y-%m-%d-%H%M%S)";
backup_time=$(date +%Y-%m-%d-%H%M%S);
backup_uuid=$(cat /proc/sys/kernel/random/uuid);
backup_id="$backup_time-$backup_uuid";
postgres_file="/backup/postgres/plausible_db-$backup_id.tar";
clickhouse_name="plausible_events_db-$backup_id.zip";
clickhouse_file="/backup/clickhouse/$clickhouse_name";
pg_dump -h plausible_db plausible_db --format=tar > "$postgres_file";

# Check all tables before backing up
clickhouse-client --host plausible_events_db --query "CHECK ALL TABLES FORMAT TSVWithNames SETTINGS check_query_single_value_result = 0" |
    awk -F '\t' '
        NR == 1 && ($1 != "database" || $2 != "table" || $3 != "part_path" || $4 != "is_passed") {
            print "ERROR: Unexpected ClickHouse integrity check output." > "/dev/stderr"
            failed = 1
        }
        NR > 1 && $4 != "1" { failed = 1 }
        { print }
        END {
            if (NR == 0) {
                print "ERROR: Empty ClickHouse integrity check output." > "/dev/stderr"
                failed = 1
            }
            if (failed) {
                print "ERROR: ClickHouse integrity check failed." > "/dev/stderr"
                exit 1
            }
        }';

clickhouse-client --host plausible_events_db --query "BACKUP DATABASE plausible_events_db TO Disk('backup_disk', '$clickhouse_name')";

echo "Uploading backups to R2";
aws s3 cp "$clickhouse_file" "s3://$R2_BUCKET/$BACKUP_TO_SERVER_NAME/clickhouse/$clickhouse_name" --only-show-errors --endpoint-url "$R2_ENDPOINT" --region auto;
aws s3 cp "$postgres_file" "s3://$R2_BUCKET/$BACKUP_TO_SERVER_NAME/postgres/$(basename "$postgres_file")" --only-show-errors --endpoint-url "$R2_ENDPOINT" --region auto;

source /scripts/backup-logs.sh;
backup_logs;

echo "Backup finished at $(date +%Y-%m-%d-%H%M%S)";