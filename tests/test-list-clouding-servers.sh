#!/bin/sh
set -eu

script=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)/crontab/scripts/list-clouding-servers.sh
tmp=$(mktemp -d)
trap 'rm -f "$tmp/curl" "$tmp/output" "$tmp/error"; rmdir "$tmp"' EXIT

cat > "$tmp/curl" <<'MOCK'
#!/bin/sh
cat >/dev/null
case "$*" in
    *page=1\&*) page=1 ;;
    *page=2\&*) page=2 ;;
    *) exit 1 ;;
esac
if [ "$page" = 2 ] && [ "$SCENARIO" = error ]; then
    exit 22
fi
if [ "$page" = 2 ] && [ "$SCENARIO" = invalid ]; then
    printf '%s\n' '{"servers":[{"name":"broken"}],"links":{"next":null}}'
elif [ "$page" = 1 ]; then
    printf '%s\n' '{"servers":[{"name":"First","id":"id1","status":"Active","publicPorts":[{"ipAddress":"192.0.2.1"}]}],"links":{"next":"next"}}'
else
    printf '%s\n' '{"servers":[{"name":"Second","id":"id2","status":"Archived","publicPorts":[]}],"links":{"next":null}}'
fi
MOCK
chmod +x "$tmp/curl"
export CLOUDING_APIKEY=test-key PATH="$tmp:$PATH"

SCENARIO=ok sh "$script" >"$tmp/output"
grep -F 'First   id1  192.0.2.1  Active' "$tmp/output" >/dev/null
grep -F 'Second  id2  -          Archived' "$tmp/output" >/dev/null

for scenario in invalid error; do
    if SCENARIO=$scenario sh "$script" >"$tmp/output" 2>"$tmp/error"; then
        echo "Expected $scenario scenario to fail" >&2
        exit 1
    fi
    test ! -s "$tmp/output"
    test -s "$tmp/error"
done

echo "Clouding server listing tests passed"
