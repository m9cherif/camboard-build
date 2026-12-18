<?php
declare(strict_types=1);

$manifestPath = __DIR__ . '/../../windows/manifest.json';
$version = '';
if (is_file($manifestPath)) {
    $manifest = json_decode((string) file_get_contents($manifestPath), true);
    if (is_array($manifest) && isset($manifest['version']) && is_string($manifest['version'])) {
        $version = preg_replace('/[^a-f0-9]/i', '', $manifest['version']);
    }
}

$target = '/windows/CamBoard-Windows-x64.zip';
if ($version !== '') {
    $target .= '?v=' . substr($version, 0, 12);
}

header('Cache-Control: no-store, max-age=0');
header('Location: ' . $target, true, 302);
