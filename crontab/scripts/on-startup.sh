#!/bin/bash

if ! source /run/secrets/plausible-conf; then
    echo "ERROR: Could not load Plausible configuration." >&2
    exit 1
fi

if [ "${DISABLE_CRON_SCRIPTS:-}" = true ]; then
    echo "Automated cron jobs are disabled."
    exec sleep infinity
fi

/scripts/cron-restore.sh >> /logs/restore-script.log 2>&1;
/scripts/cron-logs-backup.sh >> /logs/logs-backup-script.log 2>&1;
exec crond -l 2 -L /var/log/cron.log -f