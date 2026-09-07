#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp_dir="$(mktemp -d)"
cleanup() {
    rm -rf "${tmp_dir}"
}
trap cleanup EXIT

export NO_COLOR=1
export MOODLEKIT_PHP_ETC_DIR="${tmp_dir}/php-etc"
export MOODLEKIT_PHP_RUN_DIR="${tmp_dir}/php-run"
export PATH="${tmp_dir}/bin:${PATH}"

mkdir -p "${MOODLEKIT_PHP_ETC_DIR}/8.3/fpm/pool.d" \
    "${MOODLEKIT_PHP_ETC_DIR}/8.3/cli" \
    "${MOODLEKIT_PHP_RUN_DIR}" \
    "${tmp_dir}/bin" \
    "${tmp_dir}/moodle/admin/cli"

printf '#!/usr/bin/env bash\nexit 0\n' > "${tmp_dir}/bin/php8.3"
printf '#!/usr/bin/env bash\nexit 0\n' > "${tmp_dir}/bin/php-fpm8.3"
chmod +x "${tmp_dir}/bin/php8.3" "${tmp_dir}/bin/php-fpm8.3"

cat > "${MOODLEKIT_PHP_ETC_DIR}/8.3/fpm/pool.d/moodle_live52.conf" << POOL
[moodle_live52]
listen = ${MOODLEKIT_PHP_RUN_DIR}/php8.3-fpm-moodle_live52.sock
pm.max_children = 4
POOL
touch "${MOODLEKIT_PHP_RUN_DIR}/php8.3-fpm-moodle_live52.sock"

# shellcheck source=../lib/common.sh
source "${REPO_ROOT}/lib/common.sh"

find_moodle_config_file() {
    return 1
}

validate_php_moodle_compat() {
    return 0
}

PHP_VERSION=8.4
FPM_POOL_CONF="${MOODLEKIT_PHP_ETC_DIR}/8.4/fpm/pool.d/live52.conf"
MOODLE_DIR="${tmp_dir}/moodle"
MOODLE_VERSION=5.2

detected="$(detect_site_php_version "live52" "${MOODLE_DIR}" "${PHP_VERSION}")"
[[ "${detected}" == "8.3" ]] || {
    echo "Expected existing FPM pool to select PHP 8.3, got ${detected}" >&2
    exit 1
}

resolve_site_php_runtime "live52" "${MOODLE_DIR}" "${MOODLE_VERSION}" "${PHP_VERSION}"
[[ "${SITE_PHP_VERSION}" == "8.3" ]]
[[ "${SITE_PHP_CLI}" == "${tmp_dir}/bin/php8.3" ]]
[[ "${SITE_FPM_POOL_CONF}" == "${MOODLEKIT_PHP_ETC_DIR}/8.3/fpm/pool.d/moodle_live52.conf" ]]
[[ "${SITE_FPM_SERVICE}" == "php8.3-fpm" ]]

echo "PHP runtime resolver test passed"
