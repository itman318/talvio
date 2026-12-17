import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../lib/core/updater.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationCachePath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cancel midway removes the partial APK without reporting a network error', () async {
    final original = PathProviderPlatform.instance;
    final dir = await Directory.systemTemp.createTemp();
    PathProviderPlatform.instance = _Paths(dir.path);
    final up = AppUpdater.instance;
    up.info = UpdateInfo({'update': true, 'latest_build': 99, 'url': 'https://example.invalid/app.apk', 'size': 8});
    void cancelAfterData() {
      if (up.stage == UpdateStage.downloading && up.progress > 0) up.cancel();
    }
    up.addListener(cancelAfterData);
    addTearDown(() async {
      up.removeListener(cancelAfterData);
      up.info = null;
      PathProviderPlatform.instance = original;
      await dir.delete(recursive: true);
    });
    await http.runWithClient(up.downloadAndInstall, () => MockClient((_) async => http.Response('part', 200)));
    expect(up.stage, UpdateStage.idle);
    expect(up.error, isNull);
    expect(up.progress, 0);
    expect(Directory('${dir.path}/updates').listSync(), isEmpty);
  });
}
