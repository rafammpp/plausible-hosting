#!/bin/sh

cd "$(dirname "$0")" || exit 1;
git pull;
docker compose build;
docker compose up -d;