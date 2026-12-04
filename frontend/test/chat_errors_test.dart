import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/services/api_service.dart';
import 'package:smarteat/services/chat_errors.dart';

void main() {
  test('different causes produce different messages', () {
    final messages = <String>[
      describeChatError(TimeoutException(
          'AI response took too long', const Duration(seconds: 65))),
      describeChatError(const ChatApiException(
          code: 'gemini_unreachable', message: 'down', statusCode: 503)),
      describeChatError(const ChatApiException(
          code: 'ai_timeout', message: 'slow', statusCode: 504)),
      describeChatError(const ChatApiException(
          code: 'gemini_connection_lost', message: 'reset', statusCode: 502)),
      describeChatError(const ChatApiException(
          code: 'invalid_message', message: 'empty', statusCode: 400)),
      describeChatError(const ChatApiException(
          code: 'empty_response', message: 'blank', statusCode: 502)),
      describeChatError(const ChatApiException(
          code: 'no_token', message: 'missing', statusCode: 401)),
      describeChatError(const ChatApiException(
          code: 'invalid_token', message: 'rejected', statusCode: 401)),
      describeChatError(const ChatApiException(
          code: 'tenant_required', message: 'unlinked', statusCode: 403)),
      describeChatError(const ChatApiException(
          code: 'eatery_required', message: 'missing tenant', statusCode: 403)),
      describeChatError(const ChatApiException(
          code: 'tenant_lookup_failed', message: 'quota', statusCode: 503)),
      describeChatError(const ChatApiException(
          code: 'weird_new_code', message: 'boom', statusCode: 418)),
      describeChatError(const SocketException('Connection refused')),
      describeChatError(const SocketException('Failed host lookup')),
      describeChatError(const FormatException('Unexpected character')),
      describeChatError(StateError('bad state')),
    ];

    final unique = messages.toSet();
    expect(unique.length, messages.length,
        reason: 'each distinct cause must get its own message');
  });

  test('points at the right fix for each cause', () {
    expect(
      describeChatError(const SocketException('Connection refused')),
      contains('backend'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'gemini_unreachable', message: 'down', statusCode: 503)),
      contains('AI service'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'ai_timeout', message: 'slow', statusCode: 504)),
      contains('response limit'),
    );
    expect(
      describeChatError(TimeoutException('slow', const Duration(seconds: 65))),
      contains('too long'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'server_error', message: 'kaboom', statusCode: 500)),
      contains('kaboom'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'unauthorized', message: 'nope', statusCode: 401)),
      contains('session'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'no_token', message: 'missing', statusCode: 401)),
      contains('sign-in token'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'invalid_token', message: 'rejected', statusCode: 401)),
      contains('rejected'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'tenant_required', message: 'unlinked', statusCode: 403)),
      contains('linked to an eatery'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'eatery_required', message: 'missing tenant', statusCode: 403)),
      contains('eatery assignment'),
    );
    expect(
      describeChatError(const ChatApiException(
          code: 'tenant_lookup_failed', message: 'quota', statusCode: 503)),
      contains('database quota'),
    );
  });

  test('unknown errors keep their cause visible in the message', () {
    final message = describeChatError(StateError('cache miss while building'));

    expect(message, contains('StateError'));
    expect(message, contains('cache miss while building'));
  });

  test('web fetch failures explain the likely browser-side causes', () {
    for (final transportMessage in <String>[
      'Failed to fetch',
      'XMLHttpRequest error',
      'Load failed',
    ]) {
      final message = describeChatError(ChatApiException(
        code: 'network_unavailable',
        message: transportMessage,
      ));

      expect(message, contains('CORS'));
      expect(message, contains('origin'));
      expect(message, contains('API URL'));
      expect(message, contains('HTTPS'));
      expect(message, contains('service-worker'));
      expect(message, contains('backend'));
    }
  });
}
