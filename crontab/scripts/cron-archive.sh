#!/bin/bash
source /run/secrets/plausible-conf;
if [ -f /locks/setting-up.lock ]; then
    exit 0;
fi
# script to archive this server on inactivity
echo "Started at $(date +%Y-%m-%d-%H%M%S)";

if [ "$FOLLOWER" = true ]; then
    exec 9>>/locks/operation.lock
    if ! flock -n 9; then
        echo "Cannot acquire the operation lock; skipping archive." >&2
        exit 0
    fi
    if [ -f /locks/setting-up.lock ]; then
        exit 0
    fi
    uptime_seconds=$(awk '{print int($1)}' /proc/uptime);
    if ! has_activity=$(bash /scripts/activity-check.sh); then
        echo "ERROR: Could not check activity; cannot archive." >&2
        exit 1
    fi
    if [ "$has_activity" = false ] && [ $uptime_seconds -gt 600 ]; then
        echo "No activity detected, archiving server, but first let's try to restore";
        if bash /scripts/restore-db-contents.sh; then
            :
        else
            restore_status=$?
            echo "ERROR: Restore failed (exit status $restore_status); continuing with archive checks." >&2
        fi

        if ! has_activity=$(bash /scripts/activity-check.sh); then
            echo "ERROR: Could not check activity after restore; cannot archive." >&2
            exit 1
        fi
        if [ "$has_activity" != false ] || [ -f /locks/setting-up.lock ]; then
            echo "Activity or setup detected after restore; skipping archive."
            exit 0
        fi

        if [ -z "$CLOUDING_SERVER_ID" ]; then
            echo "ERROR: CLOUDING_SERVER_ID is not set; cannot archive this server." >&2;
            exit 1;
        fi
        curl --fail --silent --show-error -X POST \
            -H "Content-Type: application/json" \
            -H "X-API-KEY: $CLOUDING_APIKEY" \
            "https://api.clouding.io/v1/servers/$CLOUDING_SERVER_ID/archive" || {
                echo "ERROR: Failed to archive Clouding server $CLOUDING_SERVER_ID." >&2;
                exit 1;
            }
    fi
else 
    exit 0;
fi
