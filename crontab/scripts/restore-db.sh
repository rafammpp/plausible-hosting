#!/bin/bash

exec 9>>/locks/operation.lock
if ! flock -n 9; then
    echo "Cannot acquire the operation lock; another operation may be in progress." >&2
    exit 1
fi

if [ -f /locks/setting-up.lock ]; then
    echo "Setup is in progress or incomplete; cannot restore." >&2
    exit 1
fi

bash /scripts/restore-db-contents.sh "$@"
