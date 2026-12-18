<?php
declare(strict_types=1);
header('Content-Type: application/json');

function respond(int $status, array $body): void {
    http_response_code($status);
    echo json_encode($body);
    exit;
}

function remove_tree(string $path): void {
    if (!is_dir($path)) {
        if (is_file($path) || is_link($path)) @unlink($path);
        return;
    }
    $items = new RecursiveIteratorIterator(
        new RecursiveDirectoryIterator($path, FilesystemIterator::SKIP_DOTS),
        RecursiveIteratorIterator::CHILD_FIRST
    );
    foreach ($items as $item) {
        if ($item->isDir() && !$item->isLink()) {
            @rmdir($item->getPathname());
        } else {
            @unlink($item->getPathname());
        }
    }
    @rmdir($path);
}

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
    respond(405, ['ok' => false, 'error' => 'POST required']);
}

$tokenFile = '/home/u170282392/domains/camboard.chrif.net/private/windows_deploy_token';
$expected = is_readable($tokenFile) ? trim((string) file_get_contents($tokenFile)) : '';
$provided = (string) ($_SERVER['HTTP_X_DEPLOY_TOKEN'] ?? '');
if ($expected === '' || !hash_equals($expected, $provided)) {
    respond(401, ['ok' => false, 'error' => 'unauthorized']);
}

if (!isset($_FILES['bundle']) || !is_uploaded_file($_FILES['bundle']['tmp_name']) || (int) $_FILES['bundle']['error'] !== UPLOAD_ERR_OK) {
    respond(400, ['ok' => false, 'error' => 'bundle upload missing']);
}
if ((int) $_FILES['bundle']['size'] > 400 * 1024 * 1024) {
    respond(413, ['ok' => false, 'error' => 'bundle too large']);
}

$public = '/home/u170282392/domains/opencode1.chrif.net/public_html/camboard-site';
$target = $public . '/windows';
$suffix = bin2hex(random_bytes(5));
$temp = $public . '/windows.new.' . $suffix;
$old = $public . '/windows.old.' . $suffix;

$zip = new ZipArchive();
if ($zip->open($_FILES['bundle']['tmp_name']) !== true) {
    respond(400, ['ok' => false, 'error' => 'invalid zip']);
}
if (!@mkdir($temp, 0755, true) && !is_dir($temp)) {
    $zip->close();
    respond(500, ['ok' => false, 'error' => 'cannot create staging directory']);
}

try {
    for ($i = 0; $i < $zip->numFiles; $i++) {
        $name = str_replace('\\', '/', (string) $zip->getNameIndex($i));
        if ($name === '' || str_starts_with($name, '/') || str_contains($name, "\0")) {
            throw new RuntimeException('invalid archive entry');
        }
        $parts = explode('/', $name);
        if (in_array('..', $parts, true) || in_array('.', $parts, true)) {
            throw new RuntimeException('invalid archive entry');
        }
        $destination = $temp . '/' . $name;
        $stat = $zip->statIndex($i);
        if ($stat !== false && substr($name, -1) === '/') {
            if (!is_dir($destination) && !mkdir($destination, 0755, true)) {
                throw new RuntimeException('cannot create directory');
            }
            continue;
        }
        $parent = dirname($destination);
        if (!is_dir($parent) && !mkdir($parent, 0755, true)) {
            throw new RuntimeException('cannot create directory');
        }
        $stream = $zip->getStream($name);
        if ($stream === false) {
            throw new RuntimeException('cannot read archive entry');
        }
        $output = fopen($destination, 'wb');
        if ($output === false) {
            fclose($stream);
            throw new RuntimeException('cannot write file');
        }
        stream_copy_to_stream($stream, $output);
        fclose($stream);
        fclose($output);
    }
    $zip->close();

    if (!is_dir($temp . '/files') || !is_file($temp . '/manifest.json') || !is_file($temp . '/CamBoard-Windows-x64.zip')) {
        throw new RuntimeException('bundle is missing required files');
    }
    $manifest = json_decode((string) file_get_contents($temp . '/manifest.json'), true);
    if (!is_array($manifest) || !isset($manifest['files']) || !is_array($manifest['files'])) {
        throw new RuntimeException('invalid manifest');
    }
    file_put_contents($temp . '/.htaccess', "Options -Indexes\nAddType application/octet-stream .zip\n<IfModule mod_headers.c>\nHeader set Cache-Control \"no-cache\" \"expr=%{REQUEST_URI} =~ m#/windows/(manifest\\.json)?$#\"\n</IfModule>\n");

    if (is_dir($target) && !@rename($target, $old)) {
        throw new RuntimeException('cannot move old windows directory');
    }
    if (!@rename($temp, $target)) {
        if (is_dir($old)) @rename($old, $target);
        throw new RuntimeException('cannot activate new windows directory');
    }
    if (is_dir($old)) remove_tree($old);
    respond(200, ['ok' => true, 'version' => (string) ($manifest['version'] ?? ''), 'files' => count($manifest['files'])]);
} catch (Throwable $error) {
    remove_tree($temp);
    respond(500, ['ok' => false, 'error' => $error->getMessage()]);
}
