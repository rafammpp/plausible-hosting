#!/bin/bash

backup_logs() {
    # Upload logs to R2 and reset log files
    cp -f -r  /logs /backup/logs;
    find /logs -type f ! -name '.gitignore' -exec sh -c '>"{}"' \;

    # backup cron logs and reset them
    mv /var/log/cron.log /backup/logs/cron-$(date +%Y-%m-%d-%H%M%S).log;
    echo "" > /var/log/cron.log;

    aws s3 cp /backup/logs "s3://$R2_BUCKET/$BACKUP_TO_SERVER_NAME/logs/$(date +%Y-%m-%d-%H%M%S)" --recursive --no-progress --endpoint-url "$R2_ENDPOINT" --region auto;

    # delete local backups
    find /backup -type f -delete;
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -Ee
    trap 'status=$?; echo "ERROR: Log backup failed (exit status $status)." >&2' ERR
    exec 9>>/locks/operation.lock
    if ! flock -n 9; then
        echo "Cannot acquire the operation lock; another operation may be in progress." >&2
        exit 1
    fi
    source /run/secrets/plausible-conf
    backup_logs
fi
