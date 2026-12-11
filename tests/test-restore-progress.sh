#!/bin/bash
set -eu

if [ "${DISPOSABLE_CRON_TEST:-}" != true ] || [ ! -f /.dockerenv ]; then
    echo "Run this test in a disposable crontab container." >&2
    exit 1
fi

mode=${1:?Expected terminal or nonterminal}
mkdir -p /locks /backup /last_bks /run/secrets /test/bin
export PATH="/test/bin:$PATH"
cat > /run/secrets/plausible-conf <<'EOF'
R2_BUCKET=test-bucket
R2_ENDPOINT=https://example.com
RESTORE_FROM_SERVER_NAME=test-source
AUTO_RESIZE_DISK=false
EOF
cat > /test/bin/aws <<'EOF'
#!/bin/bash
echo "aws $*" >> /test/trace
if [ "$2" = ls ]; then
    case "$3" in
        */postgres/) name=postgres.tar ;;
        */clickhouse/|*/clickhouse/clickhouse.zip) name=clickhouse.zip ;;
        *) exit 1 ;;
    esac
    printf '2026-01-01 00:00:00 10 %s\n' "$name"
elif [ "$2" = cp ]; then
    touch "$4"
fi
EOF
cat > /test/bin/pg_restore <<'EOF'
#!/bin/bash
echo "pg_restore $*" >> /test/trace
if [ "${SCENARIO:-}" = postgres-fail ] && [ "$1" != --list ]; then
    exit 27
fi
EOF
cat > /test/bin/clickhouse-client <<'EOF'
#!/bin/bash
echo "clickhouse $*" >> /test/trace
case "$*" in
    *system.backups*) echo 'ClickHouse restore: 4 files, 1 MiB read' ;;
    *"RESTORE DATABASE"*)
        sleep 3
        if [ "${SCENARIO:-}" = clickhouse-fail ]; then exit 23; fi
        ;;
esac
EOF
cat > /test/bin/dropdb <<'EOF'
#!/bin/bash
exit 0
EOF
cp /test/bin/dropdb /test/bin/createdb
chmod +x /test/bin/*

if [ "$mode" = terminal ]; then
    test -t 1 && test -t 2
else
    if [ -t 1 ] || [ -t 2 ]; then
        echo "Expected no terminal" >&2
        exit 1
    fi
fi

reset_state() {
    : > /test/trace
    rm -f /last_bks/postgres.txt /last_bks/clickhouse.txt
}

reset_state
bash /scripts/restore-db.sh
test "$(grep -c '^aws s3 cp .*--only-show-errors' /test/trace)" -eq "$([ "$mode" = terminal ] && echo 0 || echo 2)"
if [ "$mode" = terminal ]; then
    grep -q '^pg_restore --verbose ' /test/trace
    grep -q 'system.backups' /test/trace
    grep -q '^clickhouse .*--query_id ' /test/trace
else
    ! grep -q '^pg_restore --verbose ' /test/trace
    ! grep -q 'system.backups' /test/trace
fi

for scenario in postgres-fail clickhouse-fail; do
    reset_state
    if SCENARIO=$scenario bash /scripts/restore-db.sh; then
        echo "$scenario unexpectedly succeeded" >&2
        exit 1
    else
        status=$?
    fi
    if [ "$scenario" = postgres-fail ]; then
        test "$status" -eq 27
    else
        test "$status" -eq 23
    fi
    flock -n /locks/operation.lock true
done

echo "Restore progress tests passed ($mode)"
