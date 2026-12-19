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
  final String stagingPath;

  const UpdateResult({
    required this.changedFiles,
    required this.totalBytes,
    required this.version,
    required this.stagingPath,
  });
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
      try {
        final staleMarker = File(p.join(appDir.path, _markerName));
        if (await staleMarker.exists()) await staleMarker.delete();
      } catch (_) {}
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

        return UpdateResult(
          changedFiles: changed.length,
          totalBytes: downloadedBytes,
          version: manifest.version,
          stagingPath: staging.path,
        );
      } catch (_) {
        try { await staging.delete(recursive: true); } catch (_) {}
        rethrow;
      }
    } catch (_) {
      return null;
    }
  }

  static Future<void> restartAndApply(UpdateResult update) async {
    if (!Platform.isWindows) return;
    final appDir = Directory(p.dirname(Platform.resolvedExecutable));
    final staging = Directory(update.stagingPath);
    if (!await staging.exists()) {
      throw StateError('The downloaded update files are no longer available. Please try again.');
    }

    final tempDir = Directory.systemTemp.path;
    final readyFile = File(p.join(tempDir, 'camboard-ready-$pid.flag'));
    final script = File(p.join(tempDir, 'camboard-apply-$pid.ps1'));
    try {
      if (await readyFile.exists()) await readyFile.delete();
      await script.writeAsString(_applyScript, flush: true);
    } catch (error) {
      throw StateError('Could not prepare the update helper: $error');
    }

    final Process helper;
    try {
      helper = await Process.start(
        _powershellPath,
        <String>[
          '-NoProfile',
          '-NonInteractive',
          '-ExecutionPolicy',
          'Bypass',
          '-WindowStyle',
          'Hidden',
          '-File',
          script.path,
          pid.toString(),
          staging.path,
          appDir.path,
          p.basename(Platform.resolvedExecutable),
          readyFile.path,
        ],
        mode: ProcessStartMode.detached,
        workingDirectory: appDir.path,
      );
    } catch (error) {
      throw StateError('Could not start the update helper: $error');
    }

    var helperReady = false;
    for (var i = 0; i < 80; i++) {
      if (await readyFile.exists()) {
        helperReady = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!helperReady) {
      try { helper.kill(); } catch (_) {}
      try { if (await readyFile.exists()) await readyFile.delete(); } catch (_) {}
      throw StateError(
        'The update helper did not start. CamBoard was not closed. '
        'See ${p.join(tempDir, 'camboard-update.log')} for details.',
      );
    }
    try { await readyFile.delete(); } catch (_) {}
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
  [string]$Ready
)
$log = Join-Path $env:TEMP 'camboard-update.log'
function Write-Log([string]$Message) {
  try { Add-Content -LiteralPath $log -Value ((Get-Date).ToString('s') + ' ' + $Message) } catch {}
}
function Launch-App([string]$Path, [string]$Dir) {
  try {
    $process = Start-Process -FilePath $Path -WorkingDirectory $Dir -PassThru -ErrorAction Stop
    Write-Log "launched $Path (pid $($process.Id))"
    return $true
  } catch {
    Write-Log "Start-Process failed for $Path : $_"
  }
  try {
    $explorer = Join-Path $env:SystemRoot 'explorer.exe'
    Start-Process -FilePath $explorer -ArgumentList ('"' + $Path + '"') -ErrorAction Stop
    Write-Log "launched $Path via explorer"
    return $true
  } catch {
    Write-Log "explorer launch failed: $_"
  }
  try {
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    & $cmd /d /s /c ('start "" /D "' + $Dir + '" "' + $Path + '"') | Out-Null
    Write-Log "launched $Path via cmd"
    return $true
  } catch {
    Write-Log "cmd launch failed: $_"
  }
  return $false
}
Write-Log "update helper started for pid $WaitPid"
$ErrorActionPreference = 'Stop'
try {
  Set-Content -LiteralPath $Ready -Value 'ready' -Force
} catch {
  Write-Log "could not signal readiness: $_"
  exit 1
}
$dst = $Target
$launch = Join-Path $dst $Exe
$backupRoot = $null
$applied = @()
try {
  while (Get-Process -Id $WaitPid -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 250 }
  Write-Log "app exited; applying update"
  Start-Sleep -Milliseconds 900
  $src = (Resolve-Path -LiteralPath $Source).Path
  $dst = (Resolve-Path -LiteralPath $Target).Path
  $launch = Join-Path $dst $Exe
  $backupRoot = Join-Path $dst ('.camboard-backup-' + $WaitPid + '-' + (Get-Date -Format 'yyyyMMddHHmmss'))
  New-Item -ItemType Directory -Force -Path $backupRoot | Out-Null
  $files = @(Get-ChildItem -LiteralPath $src -Recurse -File)
  foreach ($file in $files) {
    $rel = $file.FullName.Substring($src.Length).TrimStart('\')
    $dest = Join-Path $dst $rel
    $parent = Split-Path -LiteralPath $dest -Parent
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $pending = Join-Path $parent ('.' + (Split-Path -LiteralPath $dest -Leaf) + '.camboard-new')
    $backup = Join-Path $backupRoot $rel
    $backupParent = Split-Path -LiteralPath $backup -Parent
    if (-not (Test-Path -LiteralPath $backupParent)) { New-Item -ItemType Directory -Force -Path $backupParent | Out-Null }
    $copied = $false
    $lastError = $null
    for ($i = 0; $i -lt 120; $i++) {
      try {
        Copy-Item -LiteralPath $file.FullName -Destination $pending -Force
        if (Test-Path -LiteralPath $dest) {
          [System.IO.File]::Replace($pending, $dest, $backup)
        } else {
          [System.IO.File]::Move($pending, $dest)
        }
        $copied = $true
        break
      } catch {
        $lastError = $_
        try { if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending -Force -ErrorAction SilentlyContinue } } catch {}
        Start-Sleep -Milliseconds 300
      }
    }
    if (-not $copied) {
      throw "Could not replace $rel after retries: $lastError"
    }
    $applied += @{ Dest = $dest; Backup = $backup; Existed = (Test-Path -LiteralPath $backup) }
    Write-Log "updated $rel"
  }
  if ($backupRoot -and (Test-Path -LiteralPath $backupRoot)) {
    Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
  Write-Log "update applied; launching $launch"
  if (-not (Launch-App $launch $dst)) {
    Write-Log "all launch methods failed"
  }
} catch {
  Write-Log "update helper failed: $_"
  if ($applied.Count -gt 0) {
    Write-Log "rolling back $($applied.Count) file(s)"
    for ($i = $applied.Count - 1; $i -ge 0; $i--) {
      $entry = $applied[$i]
      try {
        if ($entry.Existed -and (Test-Path -LiteralPath $entry.Backup)) {
          Copy-Item -LiteralPath $entry.Backup -Destination $entry.Dest -Force
        } elseif (-not $entry.Existed -and (Test-Path -LiteralPath $entry.Dest)) {
          Remove-Item -LiteralPath $entry.Dest -Force
        }
      } catch {
        Write-Log "rollback failed for $($entry.Dest): $_"
      }
    }
  }
  if ($backupRoot -and (Test-Path -LiteralPath $backupRoot)) {
    try { Remove-Item -LiteralPath $backupRoot -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  }
  Write-Log "relaunching existing app after failed update: $launch"
  if (-not (Launch-App $launch $dst)) {
    Write-Log "fallback launch failed"
  }
} finally {
  try { if (Test-Path -LiteralPath $Source) { Remove-Item -LiteralPath $Source -Recurse -Force -ErrorAction SilentlyContinue } } catch {}
  try { if (Test-Path -LiteralPath $Ready) { Remove-Item -LiteralPath $Ready -Force -ErrorAction SilentlyContinue } } catch {}
}
''';

}
