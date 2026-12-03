import 'dart:async';

import 'package:chatapp/core/api_client.dart';
import 'package:chatapp/core/push_service.dart';
import 'package:chatapp/core/services.dart';
import 'package:chatapp/state/auth_state.dart';
import 'package:chatapp/state/chat_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends Fake implements ApiClient {
  final config = Completer<Map<String, dynamic>>();
  final configRequested = Completer<void>();
  final tokensLoaded = Completer<void>();

  @override
  void Function(ApiException)? onSessionEnded;

  @override
  bool get isLoggedIn => false;

  @override
  Future<dynamic> get(String path, {Map<String, String>? query}) {
    expect(path, '/app-config');
    configRequested.complete();
    return config.future;
  }

  @override
  Future<void> loadTokens() => tokensLoaded.future;
}

class _Push extends Fake implements PushService {
  @override
  Future<void> init() async {}
}

class _Services extends Fake implements AppServices {
  _Services(this.api);

  @override
  final _Api api;

  @override
  final push = _Push();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('startup rechecks an obsolete forced-update requirement', () async {
    FlutterSecureStorage.setMockInitialValues({
      'app_config': '{"min_app_version":"999.0.0"}',
    });
    final api = _Api();
    final services = _Services(api);
    final auth = AuthState(services, ChatStore(services));
    addTearDown(auth.dispose);
    final startup = auth.init();

    await api.configRequested.future;
    await Future<void>.delayed(Duration.zero);
    expect(auth.status, AuthStatus.loading);
    api.config.complete({'min_app_version': '0'});
    api.tokensLoaded.complete();
    await startup;
    expect(auth.status, AuthStatus.loggedOut);
  });

  test('a fresh launch gate survives in-flight session restoration', () async {
    FlutterSecureStorage.setMockInitialValues({
      'app_config': '{"min_app_version":"0"}',
    });
    final api = _Api();
    final services = _Services(api);
    final auth = AuthState(services, ChatStore(services));
    addTearDown(auth.dispose);
    final startup = auth.init();

    await api.configRequested.future;
    api.config.complete({'maintenance_mode': true});
    await Future<void>.delayed(Duration.zero);
    api.tokensLoaded.complete();
    await startup;
    await Future<void>.delayed(Duration.zero);
    expect(auth.status, AuthStatus.maintenance);
  });
}
