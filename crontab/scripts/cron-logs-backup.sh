#!/bin/bash
source /run/secrets/plausible-conf;
if [ -f /locks/setting-up.lock ]; then
    exit 0;
fi

if [ "$FOLLOWER" = true ] ; then
    echo "Started at $(date +%Y-%m-%d-%H%M%S)";
    exec bash /scripts/backup-logs.sh;
fi