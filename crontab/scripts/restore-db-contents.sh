#!/bin/bash
set -eo pipefail

# Called with the operation lock held by restore-db.sh or cron-archive.sh.

source /run/secrets/plausible-conf;
export PGUSER=postgres
export PGPASSWORD=postgres

download_options=(--only-show-errors)
postgres_options=()
if [ -t 1 ] && [ -t 2 ]; then
    download_options=()
    postgres_options=(--verbose)
fi

progress_pid=
cleanup_progress() {
    if [ -n "$progress_pid" ]; then
        kill "$progress_pid" 2>/dev/null || true
        wait "$progress_pid" 2>/dev/null || true
        progress_pid=
    fi
}
trap cleanup_progress EXIT

read_clickhouse_progress() {
    local query_id=$1
    timeout 5 clickhouse-client -h plausible_events_db --query \
        "SELECT concat('ClickHouse restore: ', toString(files_read), ' files, ', formatReadableSize(bytes_read), ' read') FROM system.backups WHERE query_id = '$query_id' ORDER BY start_time DESC LIMIT 1 FORMAT TSVRaw"
}

show_clickhouse_progress() {
    local query_id=$1 progress
    while true; do
        if ! progress=$(read_clickhouse_progress "$query_id"); then
            echo "WARNING: Could not read ClickHouse restore progress." >&2
            return 1
        fi
        if [ -n "$progress" ]; then
            printf '\r%s\033[K' "$progress" >&2
        fi
        sleep 2
    done
}

restore_clickhouse() {
    local backup_name=$1 query_id restore_status progress

    if [ -t 1 ] && [ -t 2 ]; then
        if ! query_id=$(cat /proc/sys/kernel/random/uuid); then
            echo "WARNING: Could not generate a ClickHouse progress query ID." >&2
            clickhouse-client -h plausible_events_db --query "RESTORE DATABASE plausible_events_db FROM Disk('backup_disk', '$backup_name')"
            return $?
        fi
        echo "Restoring ClickHouse; showing files and bytes read from the backup." >&2
        show_clickhouse_progress "$query_id" 9>&- &
        progress_pid=$!
        if clickhouse-client -h plausible_events_db --query_id "$query_id" --query "RESTORE DATABASE plausible_events_db FROM Disk('backup_disk', '$backup_name')"; then
            restore_status=0
        else
            restore_status=$?
        fi
        cleanup_progress
        if progress=$(read_clickhouse_progress "$query_id"); then
            if [ -n "$progress" ]; then
                printf '\r%s\033[K' "$progress" >&2
            fi
        else
            echo "WARNING: Could not read final ClickHouse restore progress." >&2
        fi
        printf '\n' >&2
        return "$restore_status"
    fi

    clickhouse-client -h plausible_events_db --query "RESTORE DATABASE plausible_events_db FROM Disk('backup_disk', '$backup_name')"
}

# first positional parameter is optional and can be the R2 folder name
if [ -n "$1" ]; then
    export RESTORE_FROM_SERVER_NAME=$1;
fi

# check if RESTORE_FROM_SERVER_NAME is set
if [ -z "$RESTORE_FROM_SERVER_NAME" ]; then
    echo "RESTORE_FROM_SERVER_NAME is not set";
    exit 1;
fi
# check if R2_BUCKET is set
if [ -z "$R2_BUCKET" ]; then
    echo "R2_BUCKET is not set";
    exit 1;
fi
# check if R2_ENDPOINT is set
if [ -z "$R2_ENDPOINT" ]; then
    echo "R2_ENDPOINT is not set";
    exit 1;
fi


# Create backup directory
mkdir -p /backup/postgres;
mkdir -p /backup/clickhouse;

chmod -R 777 /backup;

restored_postgres_bk="";
restored_clickhouse_bk="";
if [ -f /last_bks/postgres.txt ]; then
    restored_postgres_bk=$(cat /last_bks/postgres.txt);
fi
if [ -f /last_bks/clickhouse.txt ]; then
    restored_clickhouse_bk=$(cat /last_bks/clickhouse.txt);
fi
postgres_restore_completed=true;

# Download last backups from r2
last_postgres_bk=$( aws s3 ls s3://$R2_BUCKET/$RESTORE_FROM_SERVER_NAME/postgres/ --endpoint-url $R2_ENDPOINT --region auto | sort | tail -n 1 | awk '{print $4}' );
if [ -z "$last_postgres_bk" ]; then
    echo "ERROR: No PostgreSQL backup found in R2." >&2;
    exit 1;
fi
if [[ $last_postgres_bk == $restored_postgres_bk ]]; then
    echo "No new postgres backup to restore";
else
    aws s3 cp s3://$R2_BUCKET/$RESTORE_FROM_SERVER_NAME/postgres/$last_postgres_bk /backup/postgres/$last_postgres_bk "${download_options[@]}" --endpoint-url $R2_ENDPOINT --region auto;
    # Restore postgres backup
    if pg_restore --list /backup/postgres/$last_postgres_bk > /dev/null; then
        dropdb --force -h plausible_db plausible_db || exit $?;
        createdb -h plausible_db plausible_db || exit $?;
        if pg_restore "${postgres_options[@]}" -h plausible_db -d plausible_db /backup/postgres/$last_postgres_bk; then
            :
        else
            restore_status=$?;
            exit "$restore_status";
        fi
    else
        echo "PostgreSQL backup could not be validated. Leaving the database unchanged and continuing with ClickHouse; see the pg_restore diagnostic above.";
        postgres_restore_completed=false;
    fi
fi


# Restore clickhouse backup, zip format
last_clickhouse_bk=$( aws s3 ls s3://$R2_BUCKET/$RESTORE_FROM_SERVER_NAME/clickhouse/ --endpoint-url $R2_ENDPOINT --region auto | sort | tail -n 1 | awk '{print $4}' );
if [ -z "$last_clickhouse_bk" ]; then
    echo "ERROR: No ClickHouse backup found in R2." >&2;
    exit 1;
fi

if [[ $last_clickhouse_bk == $restored_clickhouse_bk ]]; then
    echo "No new clickhouse backup to restore";
else
    # get backup size before download
    bk_size=$(aws s3 ls s3://$R2_BUCKET/$RESTORE_FROM_SERVER_NAME/clickhouse/$last_clickhouse_bk --endpoint-url $R2_ENDPOINT --region auto | awk '{print $3}');
    if ! bash /scripts/resize-disk.sh "$bk_size"; then
        echo "Error resizing disk";
        exit 1;
    fi

    if ! aws s3 cp s3://$R2_BUCKET/$RESTORE_FROM_SERVER_NAME/clickhouse/$last_clickhouse_bk /backup/clickhouse/$last_clickhouse_bk "${download_options[@]}" --endpoint-url $R2_ENDPOINT --region auto; then
        echo "Error downloading clickhouse backup";
        exit 1;
    fi

    # Restore clickhouse backup
    clickhouse-client -h plausible_events_db --query "DROP DATABASE plausible_events_db";
    clickhouse-client -h plausible_events_db --query "CREATE DATABASE plausible_events_db";
    restore_clickhouse "$last_clickhouse_bk";
fi

# delete local backups
find /backup -type f -delete

if [ "$postgres_restore_completed" = true ]; then
    echo $last_postgres_bk > /last_bks/postgres.txt;
fi
echo $last_clickhouse_bk > /last_bks/clickhouse.txt;
if [ "$postgres_restore_completed" = false ]; then
    echo "ERROR: PostgreSQL was not restored because its backup failed validation." >&2;
    exit 1;
fi
