<?php
declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store, max-age=0');

function camboard_key(): string {
    foreach (['NVIDIA_API_KEY', 'NVIDIA_NIM_API_KEY'] as $name) {
        $value = getenv($name);
        if ($value === false && isset($_SERVER[$name])) $value = $_SERVER[$name];
        if (is_string($value) && trim($value) !== '') return trim($value);
    }
    $paths = [
        dirname(__DIR__, 3) . '/private/camboard-nvidia.key',
        dirname(__DIR__, 4) . '/private/camboard-nvidia.key',
        '/home/u170282392/domains/opencode1.chrif.net/private/camboard-nvidia.key',
        '/home/u170282392/domains/camboard.chrif.net/private/camboard-nvidia.key',
    ];
    $home = getenv('HOME');
    if (is_string($home) && $home !== '') $paths[] = rtrim($home, '/') . '/.config/camboard/nvidia.key';
    foreach ($paths as $path) {
        if (is_file($path) && is_readable($path)) {
            $value = trim((string) file_get_contents($path));
            if ($value !== '') return $value;
        }
    }
    return '';
}

if (($_SERVER['REQUEST_METHOD'] ?? '') === 'GET' && isset($_GET['health'])) {
    echo json_encode(['ok' => camboard_key() !== '', 'service' => 'nvidia']);
    exit;
}

if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
    http_response_code(405);
    echo json_encode(['error' => ['message' => 'POST required']]);
    exit;
}

$raw = file_get_contents('php://input');
if (!is_string($raw) || strlen($raw) > 2621440) {
    http_response_code(413);
    echo json_encode(['error' => ['message' => 'Request too large']]);
    exit;
}
$body = json_decode($raw, true);
if (!is_array($body)) {
    http_response_code(400);
    echo json_encode(['error' => ['message' => 'Invalid JSON body']]);
    exit;
}

$allowed = [
    'nvidia/nemotron-3.5-super-vl-120b-a12b',
    'nvidia/nemotron-3.5-lightning-30b-a3b',
    'nvidia/nemotron-3.5-bolt-e4b',
    'nvidia/nemotron-3-nano-omni-30b-a3b-reasoning',
];
$model = is_string($body['model'] ?? null) ? $body['model'] : $allowed[0];
if (!in_array($model, $allowed, true)) {
    http_response_code(400);
    echo json_encode(['error' => ['message' => 'Model not allowed']]);
    exit;
}
$messages = $body['messages'] ?? null;
if (!is_array($messages) || !$messages) {
    http_response_code(400);
    echo json_encode(['error' => ['message' => 'Messages required']]);
    exit;
}

$payload = [
    'model' => $model,
    'messages' => $messages,
    'max_tokens' => min(1200, max(32, (int) ($body['max_tokens'] ?? 400))),
    'temperature' => max(0.0, min(1.0, (float) ($body['temperature'] ?? 0.1))),
    'stream' => false,
];
$template = is_array($body['chat_template_kwargs'] ?? null) ? $body['chat_template_kwargs'] : [];
$template['enable_thinking'] = false;
$payload['chat_template_kwargs'] = $template;

$key = camboard_key();
if ($key === '') {
    http_response_code(503);
    echo json_encode(['error' => ['message' => 'NVIDIA key not configured']]);
    exit;
}

$url = 'https://integrate.api.nvidia.com/v1/chat/completions';
$headers = [
    'Authorization: Bearer ' . $key,
    'Content-Type: application/json',
    'Accept: application/json',
];
$encoded = json_encode($payload);

if (function_exists('curl_init')) {
    $ch = curl_init($url);
    curl_setopt_array($ch, [
        CURLOPT_POST => true,
        CURLOPT_HTTPHEADER => $headers,
        CURLOPT_POSTFIELDS => $encoded,
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_CONNECTTIMEOUT => 6,
        CURLOPT_TIMEOUT => 30,
    ]);
    $result = curl_exec($ch);
    $status = (int) curl_getinfo($ch, CURLINFO_RESPONSE_CODE);
    $error = curl_error($ch);
    curl_close($ch);
    if ($result === false) {
        http_response_code(502);
        echo json_encode(['error' => ['message' => 'NVIDIA request failed: ' . $error]]);
        exit;
    }
    http_response_code($status ?: 502);
    echo $result;
    exit;
}

$context = stream_context_create([
    'http' => [
        'method' => 'POST',
        'header' => implode("\r\n", $headers),
        'content' => $encoded,
        'timeout' => 30,
        'ignore_errors' => true,
    ],
]);
$result = @file_get_contents($url, false, $context);
if ($result === false) {
    http_response_code(502);
    echo json_encode(['error' => ['message' => 'NVIDIA request failed']]);
    exit;
}
$status = 502;
if (isset($http_response_header[0]) && preg_match('/\s(\d{3})\s/', $http_response_header[0], $match)) $status = (int) $match[1];
http_response_code($status);
echo $result;
