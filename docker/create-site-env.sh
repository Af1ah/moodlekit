#!/usr/bin/env bash
set -euo pipefail

read -r -p 'Client name (lowercase letters, numbers, and underscores): ' client_name
if [[ ! "$client_name" =~ ^[a-z][a-z0-9_]{0,31}$ ]]; then
    echo 'Enter 1–32 characters, starting with a lowercase letter.' >&2
    exit 1
fi

random_value="$(openssl rand -base64 9)"
umask 077
set -o noclobber
printf 'MOODLE_CLIENT_NAME=%s\nMOODLE_DB_PASSWORD=%s\n' "$client_name" "${random_value:0:10}" > .env
printf 'Created .env for database %s_db and user %s_user.\n' "$client_name" "$client_name"
