import 'package:chatapp/core/message_notifications.dart';
import 'package:chatapp/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('push preview and quick reply data are removed before storage', () {
    for (final flag in [null, '1']) {
      final data = MessageNotifications.safeMessageData({
        'type': 'message',
        'chat_id': '7',
        'message_id': '8',
        'title': 'Hushavia',
        'body': 'Login code: **314159**',
        'reply_token': 'synthetic',
        'security_notice': flag,
      });
      expect(data['body'], 'New security alert');
      expect(data.containsKey('reply_token'), false);
      expect(data['chat_id'], '7');
    }
  });

  test(
      'security notification preview hides the code but keeps authorized chat text',
      () {
    const body = 'Login code: **314159**';
    for (final fields in [
      {
        'meta': {'security_notice': true}
      },
      {
        'sender': {
          'id': 2,
          'first_name': 'Hushavia',
          'username': 'HushaviaCodes',
          'is_bot': true
        }
      },
    ]) {
      final message = Message.fromJson({
        'id': 1,
        'chat_id': 7,
        'type': 'text',
        'text': body,
        'created_at': '2026-12-04T00:00:00Z',
        ...fields,
      });
      expect(message.preview, 'New security alert');
      expect(message.text, body);
    }
  });
}
