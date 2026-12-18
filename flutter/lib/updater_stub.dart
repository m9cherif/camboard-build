class UpdateResult {
  final int changedFiles;
  final int totalBytes;
  final String version;

  const UpdateResult({required this.changedFiles, required this.totalBytes, required this.version});
}

class UpdateManager {
  static Future<UpdateResult?> checkAndDownload({void Function(String message)? onStatus}) async => null;

  static Future<void> restartAndApply() async {}
}
