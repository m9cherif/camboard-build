import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

const String _defaultManifestUrl = String.fromEnvironment(
  'UPDATE_MANIFEST_URL',
  defaultValue: 'https://camboard.chrif.net/windows/manifest.json',
);

class UpdateFile {
  final String path;
  final String sha256;
  final int size;
  final String url;

  const UpdateFile({required this.path, required this.sha256, required this.size, required this.url});

  factory UpdateFile.fromJson(Map<String, dynamic> json) => UpdateFile(
        path: (json['path'] ?? '').toString(),
        sha256: (json['sha256'] ?? '').toString(),
        size: (json['size'] as num?)?.toInt() ?? 0,
        url: (json['url'] ?? '').toString(),
      );
}

class UpdateManifest {
  final String version;
  final List<UpdateFile> files;

  const UpdateManifest({required this.version, required this.files});

  factory UpdateManifest.fromJson(Map<String, dynamic> json) => UpdateManifest(
        version: (json['version'] ?? '').toString(),
        files: ((json['files'] as List<dynamic>?) ?? <dynamic>[])
            .map((entry) => UpdateFile.fromJson(entry as Map<String, dynamic>))
            .toList(),
      );
}

class UpdateResult {
  final int changedFiles;
  final int totalBytes;
  final String version;

  const UpdateResult({required this.changedFiles, required this.totalBytes, required this.version});
}

class UpdateManager {
  static const String _markerName = '.update_relaunch';

  static Future<UpdateResult?> checkAndDownload({void Function(String message)? onStatus}) async {
    if (!Platform.isWindows) return null;
    try {
      final manifestUrl = Uri.parse(_defaultManifestUrl);
      final response = await http.get(manifestUrl).timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final manifest = UpdateManifest.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
      if (manifest.files.isEmpty) return null;

      final exePath = Platform.resolvedExecutable;
      final appDir = Directory(p.dirname(exePath));
      final changed = <UpdateFile>[];
      for (final file in manifest.files) {
        final localPath = _safeLocalPath(appDir.path, file.path);
        final local = File(localPath);
        if (!await local.exists()) {
          changed.add(file);
          continue;
        }
        if (await local.length() != file.size) {
          changed.add(file);
          continue;
        }
        final digest = sha256.convert(await local.readAsBytes()).toString();
        if (digest != file.sha256) changed.add(file);
      }
      if (changed.isEmpty) return null;

      final staging = await Directory.systemTemp.createTemp('camboard-update-');
      var downloadedBytes = 0;
      try {
        final client = http.Client();
        try {
          for (var i = 0; i < changed.length; i++) {
            final file = changed[i];
            onStatus?.call('Downloading update ${i + 1}/${changed.length}…');
            final uri = manifestUrl.resolve(file.url);
            final request = http.Request('GET', uri);
            final streamed = await client.send(request).timeout(const Duration(seconds: 30));
            if (streamed.statusCode != 200) {
              throw HttpException('Update download failed: ${streamed.statusCode} ${file.path}');
            }
            final target = File(_safeLocalPath(staging.path, file.path));
            await target.parent.create(recursive: true);
            final sink = target.openWrite();
            await streamed.stream.pipe(sink);
            final bytes = await target.readAsBytes();
            if (bytes.length != file.size || sha256.convert(bytes).toString() != file.sha256) {
              throw const FormatException('Downloaded update file failed verification');
            }
            downloadedBytes += bytes.length;
          }
        } finally {
          client.close();
        }

        final script = File(p.join(Directory.systemTemp.path, 'camboard-apply-${pid}.ps1'));
        await script.writeAsString(_applyScript, flush: true);
        final marker = p.join(appDir.path, _markerName);
        final args = <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          script.path,
          pid.toString(),
          staging.path,
          appDir.path,
          p.basename(exePath),
          marker,
        ];
        await Process.start(
          _powershellPath,
          args,
          mode: ProcessStartMode.detached,
          workingDirectory: appDir.path,
        );
        return UpdateResult(changedFiles: changed.length, totalBytes: downloadedBytes, version: manifest.version);
      } catch (_) {
        try { await staging.delete(recursive: true); } catch (_) {}
        rethrow;
      }
    } catch (_) {
      return null;
    }
  }

  static Future<void> restartAndApply() async {
    if (!Platform.isWindows) return;
    final appDir = Directory(p.dirname(Platform.resolvedExecutable));
    final marker = p.join(appDir.path, _markerName);
    await File(marker).writeAsString('restart', flush: true);

    var helperStarted = false;
    try {
      final script = File(p.join(Directory.systemTemp.path, 'camboard-relaunch-${pid}.ps1'));
      await script.writeAsString(_relaunchScript, flush: true);
      await Process.start(
        _powershellPath,
        <String>[
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          script.path,
          pid.toString(),
          appDir.path,
          p.basename(Platform.resolvedExecutable),
          marker,
        ],
        mode: ProcessStartMode.detached,
        workingDirectory: appDir.path,
      );
      helperStarted = true;
    } catch (_) {}

    if (!helperStarted) {
      throw StateError('Could not start the update helper. CamBoard was not closed.');
    }

    exit(0);
  }

  static String get _powershellPath {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    return p.join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  }

  static String _safeLocalPath(String root, String relative) {
    final normalized = relative.replaceAll('\\', '/');
    final parts = normalized.split('/');
    if (normalized.isEmpty || normalized.startsWith('/') || normalized.contains(':') || parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Invalid update file path');
    }
    return p.joinAll(<String>[root, ...parts]);
  }

  static const String _applyScript = r'''
param(
  [int]$WaitPid,
  [string]$Source,
  [string]$Target,
  [string]$Exe,
  [string]$Marker
)
$log = Join-Path $env:TEMP 'camboard-update.log'
function Write-Log([string]$Message) {
  try { Add-Content -LiteralPath $log -Value ((Get-Date).ToString('s') + ' ' + $Message) } catch {}
}
Write-Log "update helper started for pid $WaitPid"
try {
  while (Get-Process -Id $WaitPid -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 500 }
  Write-Log "app exited; applying update"
  Start-Sleep -Milliseconds 800
  $src = (Resolve-Path -LiteralPath $Source).Path
  $dst = (Resolve-Path -LiteralPath $Target).Path
  $files = Get-ChildItem -LiteralPath $src -Recurse -File
  foreach ($file in $files) {
    $rel = $file.FullName.Substring($src.Length).TrimStart('\')
    $dest = Join-Path $dst $rel
    $parent = Split-Path -LiteralPath $dest -Parent
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $copied = $false
    for ($i = 0; $i -lt 60; $i++) {
      try {
        Copy-Item -LiteralPath $file.FullName -Destination $dest -Force -ErrorAction Stop
        $copied = $true
        break
      } catch {
        Start-Sleep -Milliseconds 300
      }
    }
    if ($copied) { Write-Log "copied $rel" } else { Write-Log "FAILED to copy $rel" }
  }
  $shouldRelaunch = Test-Path -LiteralPath $Marker
  if ($shouldRelaunch) {
    $launch = Join-Path $dst $Exe
    Write-Log "launching $launch"
    try {
      Start-Process -FilePath $launch -WorkingDirectory $dst -ErrorAction Stop
      Write-Log "launched $launch"
      Remove-Item -LiteralPath $Marker -Force
    } catch {
      Write-Log "Start-Process failed: $_"
      try {
        & cmd.exe /c ('start "" /D "' + $dst + '" "' + $launch + '"')
        Write-Log "launched via cmd"
        Remove-Item -LiteralPath $Marker -Force
      } catch {
        Write-Log "cmd launch failed: $_"
      }
    }
  } else {
    Write-Log "no restart marker; update will apply on next launch"
  }
} catch {
  Write-Log "update helper failed: $_"
} finally {
  try { Remove-Item -LiteralPath $Source -Recurse -Force } catch {}
}
''';

  static const String _relaunchScript = r'''
param(
  [int]$WaitPid,
  [string]$Target,
  [string]$Exe,
  [string]$Marker
)
$log = Join-Path $env:TEMP 'camboard-update.log'
function Write-Log([string]$Message) {
  try { Add-Content -LiteralPath $log -Value ((Get-Date).ToString('s') + ' ' + $Message) } catch {}
}
Write-Log "relaunch watchdog started for pid $WaitPid"
try {
  while (Get-Process -Id $WaitPid -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 500 }
  for ($i = 0; $i -lt 120; $i++) {
    if (-not (Test-Path -LiteralPath $Marker)) {
      Write-Log "update helper handled relaunch"
      exit 0
    }
    Start-Sleep -Milliseconds 500
  }
  $launch = Join-Path $Target $Exe
  Write-Log "update helper did not relaunch; fallback launching $launch"
  try {
    Start-Process -FilePath $launch -WorkingDirectory $Target -ErrorAction Stop
    Write-Log "fallback launched $launch"
    Remove-Item -LiteralPath $Marker -Force
  } catch {
    Write-Log "fallback Start-Process failed: $_"
    try {
      & cmd.exe /c ('start "" /D "' + $Target + '" "' + $launch + '"')
      Write-Log "fallback launched via cmd"
      Remove-Item -LiteralPath $Marker -Force
    } catch {
      Write-Log "fallback cmd launch failed: $_"
    }
  }
} catch {
  Write-Log "relaunch watchdog failed: $_"
}
''';

}
