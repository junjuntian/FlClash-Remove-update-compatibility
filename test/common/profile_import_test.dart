import 'dart:convert';

import 'package:fl_clash/common/profile_import.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  group('parseProfileImportInput', () {
    test('parses plain http and https subscription URLs', () {
      final payload = parseProfileImportInput('  https://sub.example.com/a  ');
      expect(payload, isA<SubscriptionImportPayload>());
      final sub = payload! as SubscriptionImportPayload;
      expect(sub.url, 'https://sub.example.com/a');
      expect(sub.label, isNull);
    });

    test('parses clash install-config deep links', () {
      final payload = parseProfileImportInput(
        'clash://install-config?url=https%3A%2F%2Fexample.com%2Fsub&name=MySub',
      );
      expect(payload, isA<SubscriptionImportPayload>());
      final sub = payload! as SubscriptionImportPayload;
      expect(sub.url, 'https://example.com/sub');
      expect(sub.label, 'MySub');
    });

    test('parses clashmeta and flclash install-config deep links', () {
      for (final scheme in const ['clashmeta', 'flclash']) {
        final payload = parseProfileImportInput(
          '$scheme://install-config?url=https%3A%2F%2Fexample.com%2Fsub',
        );
        expect(payload, isA<SubscriptionImportPayload>());
      }
    });

    test('parses Shadowrocket sub:// base64 link with remarks', () {
      final encoded = base64Url
          .encode(utf8.encode('https://sub.example.com/s?token=1'))
          .replaceAll('=', '');
      final payload = parseProfileImportInput('sub://$encoded#HK%20Sub');
      expect(payload, isA<SubscriptionImportPayload>());
      final sub = payload! as SubscriptionImportPayload;
      expect(sub.url, 'https://sub.example.com/s?token=1');
      expect(sub.label, 'HK Sub');
    });

    test('parses anytls URI into standalone Clash YAML profile', () {
      final payload = parseProfileImportInput(
        'anytls://p%40ss%21@node.example.com:8443/?sni=sni.example.com&insecure=1&alpn=h2,http/1.1&fp=chrome&tfo=1&udp=0&idle_session_timeout=60#%E9%A6%99%E6%B8%AF',
      );
      expect(payload, isA<NodeProfileImportPayload>());
      final node = payload! as NodeProfileImportPayload;
      expect(node.label, '香港');

      final doc = loadYaml(node.yamlContent) as YamlMap;
      final proxies = doc['proxies'] as YamlList;
      final proxy = proxies.first as YamlMap;
      expect(proxy['name'], '香港');
      expect(proxy['type'], 'anytls');
      expect(proxy['server'], 'node.example.com');
      expect(proxy['port'], 8443);
      expect(proxy['password'], 'p@ss!');
      expect(proxy['sni'], 'sni.example.com');
      expect(proxy['skip-cert-verify'], true);
      expect(proxy['alpn'], ['h2', 'http/1.1']);
      expect(proxy['client-fingerprint'], 'chrome');
      expect(proxy['tfo'], true);
      expect(proxy['udp'], false);
      expect(proxy['idle-session-timeout'], 60);

      final rules = (doc['rules'] as YamlList).cast<String>();
      expect(rules, defaultImportRules);
    });

    test('defaults anytls port to 443 and falls back to remarks query', () {
      final payload = parseProfileImportInput(
        'anytls://secret@host.example.com?remarks=JP',
      );
      expect(payload, isA<NodeProfileImportPayload>());
      final node = payload! as NodeProfileImportPayload;
      expect(node.label, 'JP');
      final doc = loadYaml(node.yamlContent) as YamlMap;
      final proxy = (doc['proxies'] as YamlList).first as YamlMap;
      expect(proxy['port'], 443);
      expect(proxy['udp'], true);
    });

    test('rejects unsupported inputs', () {
      for (final raw in const [
        '',
        '   ',
        'hello world',
        'ftp://example.com/a',
        'clash://other?url=https://example.com',
        'anytls://host.example.com:443#no-password',
      ]) {
        expect(isSupportedProfileImportInput(raw), isFalse, reason: raw);
      }
    });
  });
}
