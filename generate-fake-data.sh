#!/bin/sh

# script that generates fake pageviews for testing purposes
# usage: ./generate-fake-data.sh

random_below() {
    value=$(od -An -N4 -tu4 /dev/urandom | tr -d ' ');
    printf '%s\n' "$((value % $1))";
}

counter=0;
while :; do
    ip=$(($(random_below 254) + 1)).$(random_below 255).$(random_below 255).$(($(random_below 254) + 1));
    range=$(($(random_below 15) + 1));
    case "$(random_below 10)" in
        0) user_agent="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/79.0.3945.79 Safari/537.36" ;;
        1) user_agent="Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/85.0.4183.121 Safari/537.36 OPR/71.0.3770.284" ;;
        2) user_agent="Mozilla/5.0 (Linux; Android 10; SM-G960F) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/85.0.4183.127 Mobile Safari/537.36" ;;
        3) user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1" ;;
        4) user_agent="Mozilla/5.0 (iPad; CPU OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1" ;;
        5) user_agent="Mozilla/5.0 (Linux; Android 13; SM-S901B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/112.0.0.0 Mobile Safari/537.36" ;;
        6) user_agent="Mozilla/5.0 (Macintosh; Intel Mac OS X 10.10; rv:41.0) Gecko/20100101 Firefox/41.0" ;;
        7) user_agent="Mozilla/5.0 (Linux; Android 4.4.2; QTAQZ3 Build/KOT49H) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/45.0.2454.84 Safari/537.36" ;;
        8) user_agent="Mozilla/5.0 (Windows NT 6.1) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/41.0.2272.101 Safari/537.36" ;;
        9) user_agent="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Ubuntu Chromium/37.0.2062.94 Chrome/37.0.2062.94 Safari/537.36" ;;
    esac

    run=1;
    while [ "$run" -le "$range" ]; do
        curl --silent --output /dev/null -i -X POST http://127.0.0.1/api/event \
        -H "User-Agent: $user_agent" \
        -H "X-Forwarded-For: $ip" \
        -H 'Content-Type: application/json' \
        --data "{\"name\":\"pageview\",\"url\":\"http://example.com/fake-pageview-$(random_below 100)\",\"domain\":\"example.com\"}"
        counter=$((counter+1));

        printf "Count:\n%d\n" "$counter";
        run=$((run + 1));
    done
done;