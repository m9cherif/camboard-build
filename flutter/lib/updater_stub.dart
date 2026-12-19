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
  static Future<UpdateResult?> checkAndDownload({void Function(String message)? onStatus}) async => null;

  static Future<void> restartAndApply(UpdateResult update) async {}
}
