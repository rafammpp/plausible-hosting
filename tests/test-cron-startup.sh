#!/bin/bash
set -eu

# Only run in a disposable, network-isolated crontab container.
if [ "${DISPOSABLE_CRON_TEST:-}" != true ] || [ ! -f /.dockerenv ]; then
    echo "Run this test in a disposable crontab container." >&2
    exit 1
fi

mkdir -p /run/secrets /logs /test/bin
export PATH="/test/bin:$PATH"
for command in cron-restore.sh cron-logs-backup.sh; do
    printf '#!/bin/sh\necho %s >> /test/trace\n' "$command" > "/scripts/$command"
    chmod +x "/scripts/$command"
done
for command in sleep crond; do
    printf '#!/bin/sh\necho %s "$@" >> /test/trace\n' "$command" > "/test/bin/$command"
    chmod +x "/test/bin/$command"
done

printf '%s\n' 'DISABLE_CRON_SCRIPTS=true' > /run/secrets/plausible-conf
: > /test/trace
/scripts/on-startup.sh > /test/output 2>&1
grep -qx 'sleep infinity' /test/trace
test "$(wc -l < /test/trace)" -eq 1

for value in false ''; do
    printf 'DISABLE_CRON_SCRIPTS=%s\n' "$value" > /run/secrets/plausible-conf
    : > /test/trace
    /scripts/on-startup.sh > /test/output 2>&1
    grep -qx 'cron-restore.sh' /test/trace
    grep -qx 'cron-logs-backup.sh' /test/trace
    grep -qx 'crond -l 2 -L /var/log/cron.log -f' /test/trace
    test "$(wc -l < /test/trace)" -eq 3
done

rm /run/secrets/plausible-conf
: > /test/trace
if /scripts/on-startup.sh > /test/output 2>&1; then
    echo "Missing configuration unexpectedly allowed startup." >&2
    exit 1
fi
grep -q 'ERROR: Could not load Plausible configuration.' /test/output
test ! -s /test/trace

echo "Cron startup tests passed"
