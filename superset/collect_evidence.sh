#!/usr/bin/env bash
# Run on team-05-en, after dashboard creation. No dashboard updates.
set -eo pipefail
cd "$(dirname "$0")"
source /usr/cloudberry-db/cloudberry-env.sh
psql -X -h team-05-nn -U team26 -d idp -v ON_ERROR_STOP=1 -f check_superset.sql | tee selfcheck.txt
# Check original input files only when available to this user.
{
    echo 'Raw input candidates: exact byte size and path (not summed; verify source against HW-6).'
    if [ "$#" -gt 0 ]; then
        for f in "$@"; do stat -c '%s bytes %n' -- "$f"; done
    else
        find "$HOME" /tmp /var/tmp -maxdepth 4 -type f -user "$(id -un)" \( -iname '*taxi*.csv*' -o -iname '*taxi*.parquet' -o -iname '*tripdata*.parquet' -o -iname '*tripdata*.csv*' -o -iname '*yellow*.csv*' \) -printf '%s bytes %p\n' 2>/dev/null || true
    fi
} | tee raw_sizes.txt
"$HOME/superset-hw7/.venv/bin/python" export_dashboard.py
