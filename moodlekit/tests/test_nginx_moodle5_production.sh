#!/usr/bin/env bash
set -euo pipefail

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
moodlekit_dir="$(cd "${test_dir}/.." && pwd)"
template="${moodlekit_dir}/templates/nginx-moodle5.conf.tpl"
site_create="${moodlekit_dir}/commands/site-create.sh"

assert_contains() {
    local file="$1"
    local expected="$2"
    grep -Fq -- "${expected}" "${file}" || {
        printf 'Missing expected text in %s: %s\n' "${file}" "${expected}" >&2
        exit 1
    }
}

assert_not_contains() {
    local file="$1"
    local unexpected="$2"
    if grep -Fq -- "${unexpected}" "${file}"; then
        printf 'Unexpected text in %s: %s\n' "${file}" "${unexpected}" >&2
        exit 1
    fi
}

assert_contains "${template}" 'try_files $uri $uri/ /r.php$is_args$args;'
assert_contains "${template}" 'try_files $fastcgi_script_name $fastcgi_script_name/ /r.php$is_args$args;'
assert_contains "${template}" 'fastcgi_param PATH_INFO        $path_info;'
assert_contains "${template}" 'location ~* \.(?:avif|bmp|gif|ico|jpe?g|png|svg|webp|woff2?|ttf|eot)$ {'
assert_contains "${template}" 'location ~* \.(?:css|js|mjs|map)$ {'
assert_not_contains "${template}" 'try_files $uri =404;'
assert_not_contains "${template}" 'limit_req zone=moodle_login'

assert_contains "${site_create}" 'touch "${cron_log}"'
assert_contains "${site_create}" 'chown www-data:www-data "${cron_log}"'
assert_contains "${site_create}" '--name=lockoutthreshold --set=10'
assert_contains "${site_create}" '--name=task_keepalive --set=0'

printf 'Moodle 5 production template checks passed.\n'
