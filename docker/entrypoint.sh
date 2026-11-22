#!/usr/bin/env bash
set -euo pipefail

for setting in MOODLE_URL MOODLE_DB_HOST MOODLE_DB_NAME MOODLE_DB_USER MOODLE_DB_PASSWORD; do
    if [[ -z "${!setting:-}" ]]; then
        echo "Missing required setting: $setting" >&2
        exit 1
    fi
done
case "${MOODLE_DB_TYPE:-mariadb}" in
    mariadb|pgsql) ;;
    *) echo "MOODLE_DB_TYPE must be mariadb or pgsql" >&2; exit 1 ;;
esac

install -d -o www-data -g www-data -m 2770 /var/moodledata
chown www-data:www-data /var/moodledata
chmod 2770 /var/moodledata
install -d -m 0755 /run/php

# The volume keeps dashboard-installed plugins. Refresh the root-owned entries
# that came with the image while preserving locally added entries.
for type in blocks local; do
    source="/opt/plugin-seed/$type"
    target="/opt/moodle/public/$type"
    manifest="$target/.image-entries"
    chown root:www-data "$target"
    chmod 1775 "$target"

    if [[ -L "$manifest" || ( -e "$manifest" && ! -f "$manifest" ) ]]; then
        echo "Invalid plugin volume manifest: $manifest" >&2
        exit 1
    fi
    if [[ -f "$manifest" && "$(stat -c %u "$manifest")" != 0 ]]; then
        echo "Plugin volume manifest must be root-owned: $manifest" >&2
        exit 1
    fi
    if [[ -f "$manifest" ]]; then
        while IFS= read -r entry; do
            [[ "$entry" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || exit 1
            if [[ ! -e "$source/$entry" ]]; then
                rm -rf -- "$target/$entry"
            fi
        done < "$manifest"
    fi

    manifest_tmp="$(mktemp "$target/.image-entries.XXXXXX")"
    shopt -s nullglob
    for path in "$source"/*; do
        entry="${path##*/}"
        destination="$target/$entry"
        if [[ -L "$destination" || ( -e "$destination" && "$(stat -c %u "$destination")" != 0 ) ]]; then
            echo "Image plugin collides with a dashboard-installed plugin: $type/$entry" >&2
            exit 1
        fi
        if [[ -d "$path" ]]; then
            mkdir -p "$destination"
            rsync -a --checksum --delete --chown=root:root --chmod=go-w "$path/" "$destination/"
        else
            install -o root -g root -m 0644 "$path" "$destination"
        fi
        printf '%s\n' "$entry" >> "$manifest_tmp"
    done
    mv -fT "$manifest_tmp" "$manifest"
done

case "${MOODLE_AUTO_INSTALL:-0}" in
    0) ;;
    1) moodle-cli auto-install ;;
    *) echo "MOODLE_AUTO_INSTALL must be 0 or 1" >&2; exit 1 ;;
esac

unset MOODLE_ADMIN_PASSWORD
exec "$@"
