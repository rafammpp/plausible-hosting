#!/bin/bash
source /run/secrets/plausible-conf;
if [ "$DISABLE_CRON_SCRIPTS" = true ] || [ -f /locks/setting-up.lock ]; then
    exit 0;
fi
# script to archive this server on inactivity
echo "Started at $(date +%Y-%m-%d-%H%M%S)";

if [ "$FOLLOWER" = true ] && [ ! -f /locks/restore-db.lock ]; then
    uptime_seconds=$(awk '{print int($1)}' /proc/uptime);
    has_activity=$(bash /scripts/activity-check.sh);
    if [ "$has_activity" = false ] && [ $uptime_seconds -gt 600 ]; then
        echo "No activity detected, archiving server, but first let's try to restore";
        bash /scripts/restore-db.sh;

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
