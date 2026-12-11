#!/bin/bash
set -eu
trap 'status=$?; if [ "$status" -ne 0 ]; then echo "Test failed; captured output:" >&2; cat /test/output /test/trace >&2; fi' EXIT

# Run inside an isolated image built from crontab/Dockerfile, with no network.
mkdir -p /locks /backup /last_bks /logs /run/secrets /test/bin
export PATH="/test/bin:$PATH"
cat > /run/secrets/plausible-conf <<'EOF'
FOLLOWER=true
DISABLE_CRON_SCRIPTS=false
R2_BUCKET=test-bucket
R2_ENDPOINT=https://example.com
RESTORE_FROM_SERVER_NAME=test-source
CLOUDING_SERVER_ID=test-id
CLOUDING_APIKEY=test-key
AUTO_RESIZE_DISK=false
EOF

cat > /test/bin/aws <<'EOF'
#!/bin/bash
echo "aws $1 $2" >> /test/trace
if [ "$2" = ls ]; then
    if [ "${SCENARIO:-}" = hold ] && [ ! -f /test/restore-held ]; then
        touch /test/restore-held
        while [ -f /test/hold ]; do sleep 0.1; done
    fi
    case "$3" in
        */postgres/) name=postgres.tar ;;
        */clickhouse/|*/clickhouse/clickhouse.zip) name=clickhouse.zip ;;
        *) echo "unexpected listing" >&2; exit 1 ;;
    esac
    if [ "${SCENARIO:-}" = activity-fail ]; then
        printf '%s GET /api/stats/?x=1 200\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > /logs/plausible.log
        echo "listing failed" >&2
        exit 1
    fi
    if [ "${SCENARIO:-}" = list-fail ]; then
        echo "listing failed" >&2
        exit 1
    fi
    printf '2026-01-01 00:00:00 10 %s\n' "$name"
elif [ "$2" = cp ]; then
    if [ "${SCENARIO:-}" = download-fail ]; then
        echo "download failed" >&2
        exit 1
    fi
    touch "$4"
    if [ "${SCENARIO:-}" = activity ]; then
        printf '%s GET /api/stats/?x=1 200\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > /logs/plausible.log
    fi
fi
EOF
cat > /test/bin/pg_restore <<'EOF'
#!/bin/bash
echo "pg_restore $*" >> /test/trace
if [ "${SCENARIO:-}" = invalid-postgres ] && [ "$1" = --list ]; then
    exit 1
fi
EOF
cat > /test/bin/clickhouse-client <<'EOF'
#!/bin/bash
echo "clickhouse $*" >> /test/trace
if [ "${SCENARIO:-}" = clickhouse-fail ]; then
    exit 1
fi
EOF
cat > /test/bin/curl <<'EOF'
#!/bin/bash
echo "curl" >> /test/trace
EOF
cat > /test/bin/dropdb <<'EOF'
#!/bin/bash
echo "dropdb" >> /test/trace
EOF
cp /test/bin/dropdb /test/bin/createdb
cat > /test/bin/awk <<'EOF'
#!/bin/bash
if [ "${2:-}" = /proc/uptime ]; then
    echo 1000
else
    exec /usr/bin/awk "$@"
fi
EOF
chmod +x /test/bin/*
touch /logs/plausible.log

reset_state() {
    : > /test/trace
    : > /logs/plausible.log
    rm -f /last_bks/postgres.txt /last_bks/clickhouse.txt /locks/setting-up.lock
}

reset_state
touch /locks/restore-db.lock /locks/archive.lock
bash /scripts/restore-db.sh > /test/output 2>&1
grep -q 'RESTORE DATABASE' /test/trace
test "$(cat /last_bks/postgres.txt)" = postgres.tar
test "$(cat /last_bks/clickhouse.txt)" = clickhouse.zip

reset_state
(
    exec 9>>/locks/operation.lock
    flock -n 9
    touch /test/held
    exec sleep 60
) &
holder=$!
for _ in $(seq 1 100); do
    [ ! -f /test/held ] || break
    sleep 0.1
done
test -f /test/held
if bash /scripts/restore-db.sh > /test/output 2>&1; then
    echo "Concurrent restore unexpectedly succeeded" >&2
    exit 1
fi
bash /scripts/cron-archive.sh > /test/output 2>&1
test ! -s /test/trace
kill -KILL "$holder"
wait "$holder" 2>/dev/null || true
bash /scripts/cron-archive.sh > /test/output 2>&1
grep -q '^curl$' /test/trace

reset_state
touch /test/hold
SCENARIO=hold bash /scripts/restore-db.sh > /test/restore-output 2>&1 &
restore_pid=$!
for _ in $(seq 1 100); do
    [ ! -f /test/restore-held ] || break
    sleep 0.1
done
test -f /test/restore-held
for script in backup-db.sh backup-logs.sh; do
    if bash "/scripts/$script" > /test/output 2>&1; then
        echo "$script unexpectedly ran during a restore" >&2
        exit 1
    fi
done
if bash /scripts/cron-restore.sh > /test/output 2>&1; then
    echo "Scheduled restore unexpectedly ran during another restore" >&2
    exit 1
fi
bash /scripts/cron-archive.sh > /test/output 2>&1
! grep -q '^curl$' /test/trace
rm /test/hold
wait "$restore_pid"

reset_state
rm /test/restore-held
touch /test/hold
SCENARIO=hold bash /scripts/cron-archive.sh > /test/archive-output 2>&1 &
archive_pid=$!
for _ in $(seq 1 100); do
    [ ! -f /test/restore-held ] || break
    sleep 0.1
done
test -f /test/restore-held
if bash /scripts/backup-db.sh > /test/output 2>&1; then
    echo "Backup unexpectedly ran during archiving" >&2
    exit 1
fi
if bash /scripts/restore-db.sh > /test/output 2>&1; then
    echo "Manual restore unexpectedly ran during archiving" >&2
    exit 1
fi
rm /test/hold
wait "$archive_pid"
grep -q '^curl$' /test/trace

reset_state
SCENARIO=list-fail bash /scripts/cron-archive.sh > /test/output 2>&1
grep -q 'ERROR: Restore failed (exit status 1)' /test/output
grep -q '^curl$' /test/trace

reset_state
SCENARIO=download-fail bash /scripts/cron-archive.sh > /test/output 2>&1
grep -q 'ERROR: Restore failed' /test/output
! grep -q '^dropdb$' /test/trace
grep -q '^curl$' /test/trace

reset_state
SCENARIO=clickhouse-fail bash /scripts/cron-archive.sh > /test/output 2>&1
grep -q 'ERROR: Restore failed' /test/output
grep -q '^curl$' /test/trace
test ! -f /last_bks/clickhouse.txt

reset_state
SCENARIO=invalid-postgres bash /scripts/cron-archive.sh > /test/output 2>&1
grep -q 'ERROR: Restore failed' /test/output
grep -q 'RESTORE DATABASE' /test/trace
! grep -q '^dropdb$' /test/trace
grep -q '^curl$' /test/trace
test ! -f /last_bks/postgres.txt
test "$(cat /last_bks/clickhouse.txt)" = clickhouse.zip

reset_state
SCENARIO=activity-fail bash /scripts/cron-archive.sh > /test/output 2>&1
grep -q 'ERROR: Restore failed' /test/output
! grep -q '^curl$' /test/trace

reset_state
SCENARIO=activity bash /scripts/cron-archive.sh > /test/output 2>&1
! grep -q '^curl$' /test/trace

reset_state
touch /locks/setting-up.lock
bash /scripts/cron-archive.sh > /test/output 2>&1
if bash /scripts/restore-db.sh > /test/output 2>&1; then
    echo "Manual restore unexpectedly ran during setup" >&2
    exit 1
fi
test ! -s /test/trace

reset_state
rm /logs/plausible.log
if bash /scripts/cron-archive.sh > /test/output 2>&1; then
    echo "Missing activity log unexpectedly allowed archive" >&2
    exit 1
fi
test ! -s /test/trace

echo "Follower lock and archive tests passed"
