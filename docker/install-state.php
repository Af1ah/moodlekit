<?php
// Inspect the database before handing installation to Moodle's own CLI.
$type = getenv('MOODLE_DB_TYPE') ?: 'mariadb';
$driver = $type === 'pgsql' ? 'pgsql' : 'mysql';
$port = getenv('MOODLE_DB_PORT') ?: ($type === 'pgsql' ? '5432' : '3306');
$host = getenv('MOODLE_DB_HOST');
$database = getenv('MOODLE_DB_NAME');
$prefix = getenv('MOODLE_DB_PREFIX') ?: 'mdl_';

if (!preg_match('/^[A-Za-z_][A-Za-z0-9_]*$/D', $prefix)
        || !ctype_digit($port) || strpbrk($host . $database, ';') !== false) {
    fwrite(STDERR, "Invalid Moodle database connection settings.\n");
    exit(1);
}

$options = [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION];
if ($driver === 'mysql') {
    $options[PDO::ATTR_TIMEOUT] = 5;
}
$dsn = "$driver:host=$host;port=$port;dbname=$database";
$dsn .= $driver === 'mysql' ? ';charset=utf8mb4' : ';connect_timeout=5';

for ($attempt = 1; $attempt <= 12; $attempt++) {
    try {
        $pdo = new PDO($dsn, getenv('MOODLE_DB_USER'), getenv('MOODLE_DB_PASSWORD'), $options);
        break;
    } catch (PDOException $e) {
        if ($attempt === 12) {
            fwrite(STDERR, "Cannot connect to the Moodle database. Check readiness, network and credentials.\n");
            exit(1);
        }
        sleep(5);
    }
}

$schema = $driver === 'mysql' ? 'DATABASE()' : 'current_schema()';
$sql = "SELECT table_name FROM information_schema.tables WHERE table_schema = $schema";
$tables = $pdo->query($sql)->fetchAll(PDO::FETCH_COLUMN);

if (in_array($prefix . 'config', $tables, true)) {
    $quote = $driver === 'mysql' ? chr(96) : '"';
    $table = $quote . $prefix . 'config' . $quote;
    $sql = "SELECT name, value FROM $table WHERE name IN ('version', 'siteadmins')";
    $config = $pdo->query($sql)->fetchAll(PDO::FETCH_KEY_PAIR);
    if (!empty($config['version']) && !empty($config['siteadmins'])
            && in_array($prefix . 'user', $tables, true)
            && in_array($prefix . 'course', $tables, true)) {
        echo "installed\n";
        exit(0);
    }
}

if ($tables) {
    fwrite(STDERR, "Auto-install requires an empty database schema. Existing tables were found.\n");
    exit(1);
}
echo "empty\n";
