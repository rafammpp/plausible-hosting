#!/bin/sh
set -eu

if [ -z "${CLOUDING_APIKEY:-}" ]; then
    if [ ! -r /run/secrets/plausible-conf ]; then
        echo "Clouding configuration is not available" >&2
        exit 1
    fi
    . /run/secrets/plausible-conf
fi

if [ -z "${CLOUDING_APIKEY:-}" ]; then
    echo "CLOUDING_APIKEY is not set" >&2
    exit 1
fi

case "$CLOUDING_APIKEY" in
    *'
'*) echo "CLOUDING_APIKEY must not contain a newline" >&2; exit 1 ;;
esac
escaped_key=$(printf '%s' "$CLOUDING_APIKEY" | sed 's/\\/\\\\/g; s/"/\\"/g')

page=1
rows=
while :; do
    if ! response=$(printf 'header = "X-API-KEY: %s"\n' "$escaped_key" |
        curl -fsS --config - "https://api.clouding.io/v1/servers?page=$page&pageSize=200"); then
        echo "Failed to retrieve Clouding servers (page $page)" >&2
        exit 1
    fi

    if ! printf '%s' "$response" | jq -e '
        (.servers | type == "array") and
        (.links | type == "object" and has("next")) and
        (.links.next == null or (.links.next | type == "string")) and
        all(.servers[];
            (.name | type == "string" and length > 0) and
            (.id | type == "string" and length > 0) and
            (.status | type == "string" and length > 0) and
            (.publicPorts | type == "array") and
            all(.publicPorts[]; .ipAddress | type == "string" and length > 0)
        )
    ' >/dev/null; then
        echo "Invalid Clouding server response (page $page)" >&2
        exit 1
    fi

    page_rows=$(printf '%s' "$response" | jq -r '
        .servers[] |
        [.name, .id, ([.publicPorts[].ipAddress] | if length == 0 then "-" else join(", ") end), .status] |
        @tsv
    ')
    if [ -n "$page_rows" ]; then
        rows="${rows}${page_rows}
"
    fi

    next_page=$(printf '%s' "$response" | jq -r '.links.next // empty')
    [ -n "$next_page" ] || break
    page=$((page + 1))
done

printf 'NAME\tID\tPUBLIC IP\tSTATUS\n%s' "$rows" | awk -F '\t' '
    {
        for (i = 1; i <= 4; i++) {
            values[NR, i] = $i
            if (length($i) > widths[i]) widths[i] = length($i)
        }
    }
    END {
        for (row = 1; row <= NR; row++) {
            format = "%-" widths[1] "s  %-" widths[2] "s  %-" widths[3] "s  %s\n"
            printf format, values[row, 1], values[row, 2], values[row, 3], values[row, 4]
        }
    }
'
