#!/bin/bash
source /run/secrets/plausible-conf;
if [ -f /locks/setting-up.lock ]; then
    exit 0;
fi
# Check if is a follower server or not (follower servers don't need to backup)

if [ "$FOLLOWER" = true ] ; then
    exit 0;
fi

echo "Started at $(date +%Y-%m-%d-%H%M%S)";
if ! bash /scripts/backup-db.sh; then
    echo "ERROR: Backup failed; not waking the follower." >&2;
    exit 1;
fi

if [ -n "$FOLLOWER_TO_WAKEUP" ] && [ -z "$FOLLOWER_TO_WAKEUP_ID" ]; then
    echo "ERROR: FOLLOWER_TO_WAKEUP is obsolete. Set FOLLOWER_TO_WAKEUP_ID to the Clouding server ID." >&2;
    exit 1;
fi

if [ -n "$FOLLOWER_TO_WAKEUP_ID" ] && [ -z "$CLOUDING_APIKEY" ]; then
    echo "ERROR: CLOUDING_APIKEY is required to wake the follower." >&2;
    exit 1;
fi

if [ -n "$FOLLOWER_TO_WAKEUP_ID" ]; then
    echo "Waking up follower server $FOLLOWER_TO_WAKEUP_ID";
    payload=$(jq -cn --arg server_id "$FOLLOWER_TO_WAKEUP_ID" '{server_id: $server_id}');
    curl --fail --silent --show-error --output /dev/null \
        -X POST \
        -H "Content-Type: application/json" \
        -H "X-API-KEY: $CLOUDING_APIKEY" \
        --data "$payload" \
        "https://api.clouding.io/v1/servers/$FOLLOWER_TO_WAKEUP_ID/unarchive" || {
            echo "ERROR: Failed to wake Clouding server $FOLLOWER_TO_WAKEUP_ID." >&2;
            exit 1;
        }
fi
