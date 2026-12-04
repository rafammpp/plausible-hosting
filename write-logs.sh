#!/bin/sh

cd "$(dirname "$0")" || exit 1;
mkdir -p docker-compose-logs;
timestamp="$(date +%F-%H%M%S)-$$";
for s in $(docker compose ps --services); do
    docker compose logs "$s" > "docker-compose-logs/$s-$timestamp.log";
done
docker compose logs > "docker-compose-logs/all-aggregated-$timestamp.log";
