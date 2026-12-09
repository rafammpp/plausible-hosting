#!/bin/sh
set -eu

cd "$(dirname "$0")"

case "${1:-}" in
    "")
        printf '%s\n' "Creating database backup before upgrading."
        docker compose exec -T crontab bash -e -c 'source /scripts/backup-db.sh'
        ;;
    --skip-backup)
        printf '%s\n' "Skipping backup; continuing with the existing backup."
        ;;
    -h|--help)
        printf '%s\n' "Usage: ./upgrade-plausible.sh [--skip-backup]"
        printf '%s\n' "By default, creates and uploads a database backup before upgrading."
        exit 0
        ;;
    *)
        printf '%s\n' "Usage: ./upgrade-plausible.sh [--skip-backup]" >&2
        exit 2
        ;;
esac

git pull --recurse-submodules
git submodule update --init --recursive
docker compose pull plausible
docker compose up -d
