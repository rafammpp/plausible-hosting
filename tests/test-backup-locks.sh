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
if [ -f /test/hold-backup ]; then
    touch /test/backup-running
    while [ -f /test/hold-backup ]; do sleep 0.1; done
fi
echo test-dump
EOF
cat > /test/bin/clickhouse-client <<'EOF'
#!/bin/bash
echo clickhouse >> /test/trace
case "$*" in
    *"BACKUP DATABASE"*) touch /backup/clickhouse/db.zip ;;
esac
EOF
cat > /test/bin/aws <<'EOF'
#!/bin/bash
echo "aws $3" >> /test/trace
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
grep -q '^aws /backup$' /test/trace
grep -q '^aws /backup/logs$' /test/trace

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
grep -q '^aws /backup/logs$' /test/trace

echo "Backup lock tests passed"
