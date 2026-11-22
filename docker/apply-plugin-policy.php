<?php
$file = $argv[1];
$source = file_get_contents($file);

$anchors = [
    'public function is_plugintype_writable($plugintype) {' => <<<'PHP'

        if (!in_array($plugintype, ['block', 'local'], true)) {
            return false;
        }
PHP,
    'public function install_plugins(array $plugins, $confirmed, $silent) {' => <<<'PHP'

        foreach ($plugins as $plugin) {
            [$type] = core_component::normalize_component($plugin->component);
            if (!in_array($type, ['block', 'local'], true)) {
                return false;
            }
        }
PHP,
];

foreach ($anchors as $anchor => $check) {
    if (substr_count($source, $anchor) !== 1) {
        throw new RuntimeException("Moodle plugin manager changed at $anchor");
    }
    $source = str_replace($anchor, $anchor . $check . "\n", $source);
}

if (file_put_contents($file, $source) === false) {
    throw new RuntimeException('Could not write the Moodle plugin policy');
}
