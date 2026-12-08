#!/bin/sh
# Run one command with stdout piped through col. POSIX sh reports just the
# last pipeline status, so collect the producer's status separately on fd 4.
col=$1
shift
exec 3>&1
producer_status=$(
    exec 4>&1
    { "$@" 3>&- 4>&-; echo "$?" >&4; } | "$col" -bx >&3 3>&- 4>&-
)
filter_status=$?
if [ "$producer_status" -ne 0 ]; then
    exit "$producer_status"
fi
exit "$filter_status"
