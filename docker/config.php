<?php
unset($CFG);
global $CFG;
$CFG = new stdClass();

$CFG->dbtype = getenv('MOODLE_DB_TYPE') ?: 'mariadb';
$CFG->dblibrary = 'native';
$CFG->dbhost = getenv('MOODLE_DB_HOST');
$CFG->dbname = getenv('MOODLE_DB_NAME');
$CFG->dbuser = getenv('MOODLE_DB_USER');
$CFG->dbpass = getenv('MOODLE_DB_PASSWORD');
$CFG->prefix = getenv('MOODLE_DB_PREFIX') ?: 'mdl_';
$CFG->dboptions = [
    'dbpersist' => false,
    'dbport' => getenv('MOODLE_DB_PORT') ?: '',
];
if ($CFG->dbtype === 'mariadb') {
    $CFG->dboptions['dbcollation'] = 'utf8mb4_unicode_ci';
}

$CFG->wwwroot = rtrim(getenv('MOODLE_URL'), '/');
$CFG->sslproxy = str_starts_with($CFG->wwwroot, 'https://');
$CFG->dataroot = '/var/moodledata';
$CFG->admin = 'admin';
$CFG->directorypermissions = 02770;
$CFG->cookiehttponly = true;
$CFG->cookiesecure = $CFG->sslproxy;

if ($redishost = getenv('MOODLE_REDIS_HOST')) {
    $CFG->session_handler_class = '\\core\\session\\redis';
    $CFG->session_redis_host = $redishost;
    $CFG->session_redis_port = (int) (getenv('MOODLE_REDIS_PORT') ?: 6379);
    $CFG->session_redis_auth = getenv('MOODLE_REDIS_PASSWORD') ?: '';
    $CFG->session_redis_prefix = hash('sha256', $CFG->wwwroot) . ':session:';
}

require_once(__DIR__ . '/lib/setup.php');
