#!/bin/bash
set -eu

# Only run in a disposable, network-isolated crontab container.
if [ "${DISPOSABLE_CRON_TEST:-}" != true ] || [ ! -f /.dockerenv ]; then
    echo "Run this test in a disposable crontab container." >&2
    exit 1
fi

mkdir -p /locks /backup/logs /logs /run/secrets /test/bin
export PATH="/test/bin:$PATH"
cat > /run/secrets/plausible-conf <<'EOF'
FOLLOWER=false
R2_BUCKET=test-bucket
R2_ENDPOINT=https://example.com
BACKUP_TO_SERVER_NAME=test-source
CLOUDING_APIKEY=test-key
FOLLOWER_TO_WAKEUP_ID=test-follower
EOF
cat > /test/bin/pg_dump <<'EOF'
#!/bin/bash
echo pg_dump >> /test/trace
if [ "${SCENARIO:-}" = pg-fail ]; then
    echo partial-dump
    exit 17
fi
if [ -f /test/hold-backup ]; then
    touch /test/backup-running
    while [ -f /test/hold-backup ]; do sleep 0.1; done
fi
echo test-dump
EOF
cat > /test/bin/clickhouse-client <<'EOF'
#!/bin/bash
echo "clickhouse $*" >> /test/trace
case "$*" in
    *"CHECK ALL TABLES"*)
        printf 'database\ttable\tpart_path\tis_passed\tmessage\n'
        if [ "${SCENARIO:-}" = check-command-fail ]; then exit 18; fi
        if [ "${SCENARIO:-}" = corrupt ]; then
            printf 'probe\ttest\tpart\t0\tcorrupt\n'
        else
            printf 'probe\ttest\tpart\t1\t\n'
        fi
        ;;
    *"BACKUP DATABASE"*)
        name=$(printf '%s\n' "$*" | sed "s/.*Disk('backup_disk', '\\([^']*\\)').*/\\1/")
        touch "/backup/clickhouse/$name"
        if [ "${SCENARIO:-}" = clickhouse-fail ]; then exit 19; fi
        ;;
esac
EOF
cat > /test/bin/aws <<'EOF'
#!/bin/bash
echo "aws $3 $4" >> /test/trace
case "${SCENARIO:-}:$3" in
    upload-clickhouse-fail:/backup/clickhouse/*) exit 20 ;;
    upload-postgres-fail:/backup/postgres/*) exit 21 ;;
    upload-logs-fail:/backup/logs) exit 22 ;;
esac
if [ "$3" = /backup/logs ] && [ -f /test/hold-logs ]; then
    touch /test/logs-running
    while [ -f /test/hold-logs ]; do sleep 0.1; done
fi
EOF
cat > /test/bin/curl <<'EOF'
#!/bin/bash
echo curl >> /test/trace
EOF
chmod +x /test/bin/*
touch /logs/plausible.log /var/log/cron.log
mkdir -p /backup/postgres /backup/clickhouse
touch /backup/postgres/stale-partial.tar /backup/clickhouse/stale-partial.zip
: > /test/trace

touch /test/hold-backup
bash /scripts/backup-db.sh > /test/backup-output 2>&1 &
backup_pid=$!
for _ in $(seq 1 100); do
    [ ! -f /test/backup-running ] || break
    sleep 0.1
done
test -f /test/backup-running

for script in backup-db.sh backup-logs.sh restore-db.sh cron-backup.sh; do
    if bash "/scripts/$script" > /test/output 2>&1; then
        echo "$script unexpectedly ran during a backup" >&2
        exit 1
    fi
    grep -q 'Cannot acquire the operation lock' /test/output
done
! grep -q '^curl$' /test/trace
if bash -e -c 'source /scripts/backup-db.sh' > /test/output 2>&1; then
    echo "Upgrade backup unexpectedly ran during a backup" >&2
    exit 1
fi
grep -q 'Cannot acquire the operation lock' /test/output

rm /test/hold-backup
wait "$backup_pid"
grep -q '^aws /backup/postgres/plausible_db-.*\.tar s3://test-bucket/test-source/postgres/' /test/trace
grep -q '^aws /backup/clickhouse/plausible_events_db-.*\.zip s3://test-bucket/test-source/clickhouse/' /test/trace
grep -q '^aws /backup/logs ' /test/trace
! grep -q 'stale-partial' /test/trace

: > /test/trace
touch /test/hold-logs
bash /scripts/backup-logs.sh > /test/logs-output 2>&1 &
logs_pid=$!
for _ in $(seq 1 100); do
    [ ! -f /test/logs-running ] || break
    sleep 0.1
done
test -f /test/logs-running
if bash /scripts/backup-db.sh > /test/output 2>&1; then
    echo "Database backup unexpectedly ran during a log backup" >&2
    exit 1
fi
grep -q 'Cannot acquire the operation lock' /test/output
rm /test/hold-logs
wait "$logs_pid"

: > /test/trace
bash -e -c 'source /scripts/backup-db.sh' > /test/output 2>&1
grep -q '^aws /backup/logs ' /test/trace

: > /test/trace
bash /scripts/backup-db.sh alternate-folder > /test/output 2>&1
grep -q '^aws /backup/postgres/.* s3://test-bucket/alternate-folder/postgres/' /test/trace
grep -q '^aws /backup/clickhouse/.* s3://test-bucket/alternate-folder/clickhouse/' /test/trace
grep -q '^aws /backup/logs s3://test-bucket/alternate-folder/logs/' /test/trace

for scenario in pg-fail check-command-fail corrupt clickhouse-fail upload-clickhouse-fail upload-postgres-fail upload-logs-fail; do
    : > /test/trace
    case "$scenario" in
        pg-fail) expected=17 ;;
        check-command-fail) expected=18 ;;
        corrupt) expected=1 ;;
        clickhouse-fail) expected=19 ;;
        upload-clickhouse-fail) expected=20 ;;
        upload-postgres-fail) expected=21 ;;
        upload-logs-fail) expected=22 ;;
    esac
    if SCENARIO=$scenario bash /scripts/backup-db.sh > /test/output 2>&1; then
        echo "$scenario unexpectedly succeeded" >&2
        exit 1
    else
        status=$?
    fi
    test "$status" -eq "$expected"
    grep -q "ERROR: Database backup failed (exit status $expected)." /test/output
    : > /test/trace
    if SCENARIO=$scenario bash /scripts/cron-backup.sh > /test/output 2>&1; then
        echo "$scenario unexpectedly succeeded" >&2
        exit 1
    fi
    grep -q 'ERROR: Database backup failed' /test/output
    grep -q 'ERROR: Backup failed; not waking the follower' /test/output
    ! grep -q '^curl$' /test/trace
    ! grep -q 'Backup finished' /test/output
    case "$scenario" in
        pg-fail|check-command-fail|corrupt|clickhouse-fail)
            ! grep -q '^aws ' /test/trace
            ;;
        upload-clickhouse-fail)
            ! grep -q '^aws /backup/postgres/' /test/trace
            ;;
    esac
done

: > /test/trace
if SCENARIO=pg-fail bash -e -c 'source /scripts/backup-db.sh' > /test/output 2>&1; then
    echo "Upgrade backup unexpectedly ignored a failed dump" >&2
    exit 1
fi
grep -q 'ERROR: Database backup failed' /test/output
! grep -q '^aws ' /test/trace

: > /test/trace
touch /backup/postgres/keep-on-log-upload-failure.tar
if SCENARIO=upload-logs-fail bash /scripts/backup-logs.sh > /test/output 2>&1; then
    echo "Log backup upload failure unexpectedly succeeded" >&2
    exit 1
fi
grep -q 'ERROR: Log backup failed' /test/output
test -f /backup/postgres/keep-on-log-upload-failure.tar

echo "Backup lock tests passed"
