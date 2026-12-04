#!/bin/sh

cd "$(dirname "$0")" || exit 1;
docker compose exec crontab cat /logs/plausible.log
