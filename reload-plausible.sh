#!/bin/sh

cd "$(dirname "$0")" || exit 1;
. ./write-logs.sh;
docker compose down --remove-orphans && docker compose up --build -d
