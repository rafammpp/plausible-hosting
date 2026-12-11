#!/bin/bash

# add /api/v2/query to take into account new plausible api
# get the last query time from plausible log excluding /current-visitors
if ! last_query=$(awk '!/\/current-visitors/ && (/\/api\/stats\// || /\/api\/v2\/query/) && /=/ && /200/ { last = $1 } END { print last }' /logs/plausible.log); then
    echo "ERROR: Could not read Plausible activity log." >&2;
    exit 1;
fi


# check if the last query is empty
if [ -z "$last_query" ]; then
    time_diff=3001;
else
    # calculate the number of seconds since the last query
    if ! query_time=$(date -d "$last_query" +%s); then
        echo "ERROR: Could not parse the last activity timestamp." >&2;
        exit 1;
    fi
    time_diff=$(($(date +%s) - query_time));
fi

# check if the difference is greater than 50 minutes
if [ $time_diff -gt 3000 ]; then
    echo false;
else
    echo true;
fi
