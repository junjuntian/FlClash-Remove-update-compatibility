import 'dart:convert';

import 'package:fl_clash/common/protocol.dart';
import 'package:fl_clash/common/yaml.dart';

sealed class ProfileImportPayload {
  const ProfileImportPayload();
}

final class SubscriptionImportPayload extends ProfileImportPayload {
  final String url;
  final String? label;

  const SubscriptionImportPayload({required this.url, this.label});
}

final class NodeProfileImportPayload extends ProfileImportPayload {
  final String label;
  final String yamlContent;

  const NodeProfileImportPayload({
    required this.label,
    required this.yamlContent,
  });
}

const defaultImportRules = <String>[
  'GEOIP,LAN,DIRECT,no-resolve',
  'GEOSITE,private,DIRECT',
  'GEOSITE,cn,DIRECT',
  'GEOIP,CN,DIRECT,no-resolve',
  'MATCH,PROXY',
];

ProfileImportPayload? parseProfileImportInput(String rawInput) {
  final trimmed = rawInput.trim();
  if (trimmed.isEmpty) {
    return null;
  }

  final lower = trimmed.toLowerCase();
  if (lower.startsWith('anytls://')) {
    return _parseAnyTlsPayload(trimmed);
  }
  if (lower.startsWith('sub://')) {
    return _parseSubPayload(trimmed);
  }

  final uri = Uri.tryParse(trimmed);
  if (uri == null) {
    return null;
  }
  final scheme = uri.scheme.toLowerCase();
  if (protocolSchemes.contains(scheme)) {
    return _parseInstallConfigPayload(uri);
  }
  if ((scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty) {
    return SubscriptionImportPayload(url: trimmed);
  }
  return null;
}

bool isSupportedProfileImportInput(String rawInput) {
  return parseProfileImportInput(rawInput) != null;
}

SubscriptionImportPayload? _parseInstallConfigPayload(Uri uri) {
  if (uri.host.toLowerCase() != 'install-config') {
    return null;
  }
  final target = uri.queryParameters['url']?.trim() ?? '';
  final targetUri = Uri.tryParse(target);
  if (targetUri == null) {
    return null;
  }
  final targetScheme = targetUri.scheme.toLowerCase();
  if ((targetScheme != 'http' && targetScheme != 'https') ||
      targetUri.host.isEmpty) {
    return null;
  }
  final name = _firstNonEmpty([uri.queryParameters['name']]);
  return SubscriptionImportPayload(url: target, label: name);
}

SubscriptionImportPayload? _parseSubPayload(String raw) {
  final withoutScheme = raw.substring('sub://'.length);
  var bodyEnd = withoutScheme.length;
  final queryIndex = withoutScheme.indexOf('?');
  final hashIndex = withoutScheme.indexOf('#');
  if (queryIndex != -1 && queryIndex < bodyEnd) {
    bodyEnd = queryIndex;
  }
  if (hashIndex != -1 && hashIndex < bodyEnd) {
    bodyEnd = hashIndex;
  }
  final encoded = withoutScheme.substring(0, bodyEnd).trim();
  final decoded = _decodeFlexibleBase64(encoded)?.trim();
  if (decoded == null || decoded.isEmpty) {
    return null;
  }

  String? outerLabel;
  if (hashIndex != -1) {
    outerLabel = _safeDecodeComponent(
      withoutScheme.substring(hashIndex + 1).trim(),
    );
  }
  if ((outerLabel == null || outerLabel.isEmpty) && queryIndex != -1) {
    final queryEnd = hashIndex != -1 && hashIndex > queryIndex
        ? hashIndex
        : withoutScheme.length;
    final query = Uri.splitQueryString(
      withoutScheme.substring(queryIndex + 1, queryEnd),
    );
    outerLabel = _firstNonEmpty([query['remarks'], query['name']]);
  }

  final inner = parseProfileImportInput(decoded);
  if (inner is! SubscriptionImportPayload) {
    return null;
  }
  return SubscriptionImportPayload(
    url: inner.url,
    label: _firstNonEmpty([outerLabel, inner.label]),
  );
}

NodeProfileImportPayload? _parseAnyTlsPayload(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.host.isEmpty) {
    return null;
  }
  final port = uri.hasPort ? uri.port : 443;
  if (port < 1 || port > 65535) {
    return null;
  }
  final password = _extractAnyTlsPassword(uri.userInfo);
  if (password == null || password.isEmpty) {
    return null;
  }

  final query = uri.queryParameters;
  final fragmentName = uri.fragment.isNotEmpty
      ? _safeDecodeComponent(uri.fragment)
      : null;
  final nodeName =
      _firstNonEmpty([fragmentName, query['remarks']]) ?? '${uri.host}:$port';

  final proxy = <String, Object>{
    'name': nodeName,
    'type': 'anytls',
    'server': uri.host,
    'port': port,
    'password': password,
    'udp': true,
  };

  final sni = _firstNonEmpty([query['sni'], query['peer']]);
  if (sni != null) {
    proxy['sni'] = sni;
  }
  if (_isTruthy(query['insecure']) || _isTruthy(query['allowInsecure'])) {
    proxy['skip-cert-verify'] = true;
  }
  final alpnRaw = query['alpn'];
  if (alpnRaw != null && alpnRaw.trim().isNotEmpty) {
    final alpn = alpnRaw
        .split(',')
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList();
    if (alpn.isNotEmpty) {
      proxy['alpn'] = alpn;
    }
  }
  final clientFingerprint = _firstNonEmpty([
    query['fp'],
    query['client-fingerprint'],
  ]);
  if (clientFingerprint != null) {
    proxy['client-fingerprint'] = clientFingerprint;
  }
  final certFingerprint = _firstNonEmpty([
    query['hpkp'],
    query['fingerprint'],
    query['pcs'],
  ]);
  if (certFingerprint != null) {
    proxy['fingerprint'] = certFingerprint;
  }
  final udpRaw = query['udp']?.trim().toLowerCase();
  if (udpRaw == '0' || udpRaw == 'false') {
    proxy['udp'] = false;
  }
  if (_isTruthy(query['tfo'])) {
    proxy['tfo'] = true;
  }
  const intMappings = <String, String>{
    'idle_session_check_interval': 'idle-session-check-interval',
    'idle_session_timeout': 'idle-session-timeout',
    'min_idle_session': 'min-idle-session',
  };
  for (final entry in intMappings.entries) {
    final value = int.tryParse(query[entry.key]?.trim() ?? '');
    if (value != null) {
      proxy[entry.value] = value;
    }
  }

  final config = <String, Object>{
    'mixed-port': 7890,
    'allow-lan': false,
    'mode': 'rule',
    'log-level': 'info',
    'ipv6': true,
    'proxies': [proxy],
    'proxy-groups': [
      <String, Object>{
        'name': 'PROXY',
        'type': 'select',
        'proxies': [nodeName, 'DIRECT'],
      },
    ],
    'rules': defaultImportRules,
  };

  return NodeProfileImportPayload(
    label: nodeName,
    yamlContent: yaml.encode(config),
  );
}

String? _extractAnyTlsPassword(String userInfo) {
  if (userInfo.isEmpty) {
    return null;
  }
  final colonIndex = userInfo.indexOf(':');
  final rawPassword = colonIndex == -1
      ? userInfo
      : userInfo.substring(colonIndex + 1);
  return _safeDecodeComponent(rawPassword);
}

String? _decodeFlexibleBase64(String input) {
  final cleaned = input.replaceAll(RegExp(r'\s+'), '');
  if (cleaned.isEmpty) {
    return null;
  }
  var normalized = cleaned.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = normalized.length % 4;
  if (remainder != 0) {
    normalized = normalized.padRight(normalized.length + (4 - remainder), '=');
  }
  try {
    return utf8.decode(base64.decode(normalized));
  } catch (_) {
    return null;
  }
}

String _safeDecodeComponent(String value) {
  try {
    return Uri.decodeComponent(value);
  } catch (_) {
    return value;
  }
}

String? _firstNonEmpty(List<String?> candidates) {
  for (final candidate in candidates) {
    final trimmed = candidate?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return trimmed;
    }
  }
  return null;
}

bool _isTruthy(String? raw) {
  final normalized = raw?.trim().toLowerCase();
  return normalized == '1' || normalized == 'true';
}
