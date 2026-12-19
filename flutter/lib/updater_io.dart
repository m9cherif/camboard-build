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
    final script = File(p.join(tempDir, 'camboard-apply-$pid.cmd'));
    final launcher = File(p.join(tempDir, 'camboard-launch-$pid.vbs'));
    final logFile = File(p.join(tempDir, 'camboard-update.log'));
    try {
      if (await readyFile.exists()) await readyFile.delete();
      final scriptText = _applyScript.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');
      await script.writeAsString(scriptText, flush: true);
      await launcher.writeAsString(
        'CreateObject("WScript.Shell").Run "cmd.exe /d /c call " & Chr(34) & WScript.Arguments(0) & Chr(34), 0, False\r\n',
        flush: true,
      );
      await logFile.writeAsString(
        '${DateTime.now().toIso8601String()} app preparing update helper for pid $pid\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (error) {
      throw StateError('Could not prepare the update helper: $error');
    }

    final Process helper;
    try {
      helper = await Process.start(
        _wscriptPath,
        <String>['//B', '//Nologo', launcher.path, script.path],
        mode: ProcessStartMode.detached,
        workingDirectory: appDir.path,
        environment: <String, String>{
          'CBOARD_PID': pid.toString(),
          'CBOARD_SOURCE': staging.path,
          'CBOARD_TARGET': appDir.path,
          'CBOARD_EXE': p.basename(Platform.resolvedExecutable),
          'CBOARD_READY': readyFile.path,
        },
      );
    } catch (error) {
      try {
        await logFile.writeAsString(
          '${DateTime.now().toIso8601String()} could not start update helper: $error\n',
          mode: FileMode.append,
          flush: true,
        );
      } catch (_) {}
      throw StateError('Could not start the update helper: $error');
    }

    var helperReady = false;
    for (var i = 0; i < 300; i++) {
      if (await readyFile.exists()) {
        helperReady = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!helperReady) {
      try { helper.kill(); } catch (_) {}
      try { if (await readyFile.exists()) await readyFile.delete(); } catch (_) {}
      try { await launcher.delete(); } catch (_) {}
      throw StateError(
        'The update helper did not start. CamBoard was not closed. '
        'See ${logFile.path} for details.',
      );
    }
    try { await readyFile.delete(); } catch (_) {}
    try { await launcher.delete(); } catch (_) {}
    exit(0);
  }

  static String get _wscriptPath {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    return p.join(root, 'System32', 'wscript.exe');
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
@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "LOG=%TEMP%\camboard-update.log"
call :log "update helper started for pid %CBOARD_PID%"
> "%CBOARD_READY%" echo ready
if not exist "%CBOARD_READY%" (
  call :log "could not signal readiness"
  exit /b 1
)
set "SRC=%CBOARD_SOURCE%"
set "DST=%CBOARD_TARGET%"
set "EXE=%CBOARD_EXE%"
set "BACKUP=%TEMP%\camboard-backup-%CBOARD_PID%-%RANDOM%%RANDOM%"
set "LAUNCH=%DST%\%EXE%"
set "WAITED=0"

:wait
"%SystemRoot%\System32\tasklist.exe" /FI "PID eq %CBOARD_PID%" /NH 2>nul | "%SystemRoot%\System32\findstr.exe" /C:"%CBOARD_PID%" >nul
if errorlevel 1 goto app_exited
set /a WAITED+=1
if %WAITED% GEQ 60 (
  call :log "timed out waiting for app to exit"
  exit /b 1
)
"%SystemRoot%\System32\ping.exe" -n 2 127.0.0.1 >nul
goto wait
:app_exited
call :log "app exited; applying update"
"%SystemRoot%\System32\ping.exe" -n 2 127.0.0.1 >nul

if not exist "%BACKUP%" mkdir "%BACKUP%"
"%SystemRoot%\System32\robocopy.exe" "%DST%" "%BACKUP%" /E /COPY:DAT /R:5 /W:1 /NFL /NDL /NJH /NJS /NP >nul
set "RC=%ERRORLEVEL%"
if %RC% GEQ 8 goto backup_failed

"%SystemRoot%\System32\robocopy.exe" "%SRC%" "%DST%" /E /COPY:DAT /IS /R:120 /W:1 /NFL /NDL /NJH /NJS /NP >nul
set "RC=%ERRORLEVEL%"
if %RC% GEQ 8 goto apply_failed
call :log "update applied; launching app"
call :launch
call :cleanup
exit /b 0

:backup_failed
call :log "backup failed; update not applied"
goto relaunch

:apply_failed
call :log "update failed; rolling back"
"%SystemRoot%\System32\robocopy.exe" "%BACKUP%" "%DST%" /E /COPY:DAT /IS /R:120 /W:1 /NFL /NDL /NJH /NJS /NP >nul
set "RC=%ERRORLEVEL%"
if %RC% GEQ 8 call :log "rollback failed"

:relaunch
call :log "relaunching existing app"
call :launch
call :cleanup
exit /b 0

:launch
if not exist "%LAUNCH%" (
  call :log "launch target missing"
  exit /b 1
)
start "" /D "%DST%" "%LAUNCH%"
if not errorlevel 1 (
  call :log "launched app"
  exit /b 0
)
call :log "start failed; trying explorer"
"%SystemRoot%\explorer.exe" "%LAUNCH%"
call :log "requested explorer launch"
exit /b 0

:cleanup
if exist "%SRC%" rmdir /s /q "%SRC%" >nul 2>&1
if exist "%BACKUP%" rmdir /s /q "%BACKUP%" >nul 2>&1
if exist "%CBOARD_READY%" del /f /q "%CBOARD_READY%" >nul 2>&1
exit /b 0

:log
>>"%LOG%" echo %DATE% %TIME% %~1
exit /b 0
''';

}
