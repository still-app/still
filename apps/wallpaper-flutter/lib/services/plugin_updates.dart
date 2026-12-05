import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/plugin_catalog_entry.dart';
import '../platform/application_resources.dart';
import '../platform/portable_paths.dart';
import 'core_bridge.dart';
import 'download_policy.dart';

typedef ChannelDownload = Future<List<int>> Function(Uri url, int maxBytes);

/// Channels contain data and portable Wasm packages, never executable host code.
/// Order selects a publisher once; subsequent updates stay on that channel.
class PluginUpdates extends ChangeNotifier {
  PluginUpdates(
    this.bridge,
    this.paths, {
    AssetBundle? assets,
    Directory? packages,
    ApplicationResources? resources,
    ChannelDownload? download,
    DownloadPolicy? downloadPolicy,
    Future<Object?> Function(Map<String, Object?>)? install,
    DateTime Function()? now,
  }) : _assets = assets ?? rootBundle,
       _browseBundledAssets =
           assets != null || (packages == null && resources == null),
       _packages =
           packages ??
           (resources ?? ApplicationResources.discover()).pluginPackages,
       _downloadOverride = download,
       _downloadPolicy = downloadPolicy,
       _install =
           install ?? ((arguments) => bridge.request('sources', arguments)),
       _now = now ?? DateTime.now;

  final CoreBridge bridge;
  final PortablePaths paths;
  final AssetBundle _assets;
  final bool _browseBundledAssets;
  final Directory _packages;
  final ChannelDownload? _downloadOverride;
  final DownloadPolicy? _downloadPolicy;
  final Future<Object?> Function(Map<String, Object?>) _install;
  final DateTime Function() _now;

  Future<String?> _resolveProxyUrl() async {
    if (!bridge.available) return null;
    try {
      final response = await bridge.request('sources', {
        'command': 'get_proxy',
      });
      if (response is Map) {
        final raw = response['url'];
        if (raw is String && raw.trim().isNotEmpty) {
          return raw.trim();
        }
      }
    } catch (_) {
      // Ignore proxy lookup errors so plugin browsing degrades cleanly.
    }
    return null;
  }

  Future<List<int>> _download(Uri url, int maxBytes) async {
    if (_aborted || _disposed) {
      throw HttpException('Plugin update aborted', uri: url);
    }
    if (_downloadPolicy case final policy?) {
      await policy.check();
    }
    if (_aborted || _disposed) {
      throw HttpException('Plugin update aborted', uri: url);
    }
    if (_downloadOverride case final custom?) return custom(url, maxBytes);
    final proxyUrl = await _resolveProxyUrl();
    if (_aborted || _disposed) {
      throw HttpException('Plugin update aborted', uri: url);
    }
    return downloadChannelFile(
      url,
      maxBytes,
      proxyUrl: proxyUrl,
      activeClients: _activeClients,
    );
  }

  Future<void> _deleteStaging(Directory directory) async {
    for (var attempt = 0; ; attempt++) {
      try {
        await directory.delete(recursive: true);
        return;
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        if (!Platform.isWindows || (code != 32 && code != 33) || attempt >= 5) {
          rethrow;
        }
        // Windows can briefly retain a sharing/lock violation after package
        // I/O. Keep cleanup inside the admitted operation so maintenance drains
        // it too; persistent locks and other filesystem failures still surface.
        await Future<void>.delayed(Duration(milliseconds: 50 << attempt));
      }
    }
  }

  final List<String> _channels = [];
  final Map<String, String> _origins = {};
  final Set<String> _dismissedBundled = {};
  List<String> get channels => List.unmodifiable(_channels);
  bool automatic = true;
  bool busy = false;
  bool waitingForWifi = false;
  List<String> issues = const [];
  List<PluginCatalogEntry> catalog = const [];
  List<String> catalogIssues = const [];
  DateTime? lastCheck;
  bool _lastCheckFailed = false;
  bool _disposed = false;
  bool _aborted = false;
  final Set<HttpClient> _activeClients = {};
  Completer<void>? _operation;
  Map<String, Object?>? _lastListedPlugins;
  Future<void>? get pending => _operation?.future;

  void abortNetwork() {
    _aborted = true;
    final clients = _activeClients.toList();
    _activeClients.clear();
    for (final client in clients) {
      client.close(force: true);
    }
  }

  void resetAbort() {
    _aborted = false;
  }

  Map<String, Object?>? takeLastListedPlugins() {
    final snapshot = _lastListedPlugins;
    _lastListedPlugins = null;
    return snapshot;
  }

  Future<void> load() async {
    final stored = await bridge.request('get_setting', {
      'key': 'plugins.updates',
    });
    if (stored is String && stored.isNotEmpty) {
      final value = jsonDecode(stored) as Map;
      _channels
        ..clear()
        ..addAll((value['channels'] as List? ?? const []).cast<String>());
      _origins
        ..clear()
        ..addAll((value['origins'] as Map? ?? const {}).cast<String, String>());
      _dismissedBundled
        ..clear()
        ..addAll(
          (value['dismissed_bundled'] as List? ?? const []).cast<String>(),
        );
      automatic = value['automatic'] != false;
      lastCheck = DateTime.tryParse(value['last_check'] as String? ?? '');
      _lastCheckFailed = value['last_check_failed'] == true;
    } else {
      const official = String.fromEnvironment(
        'STILL_PLUGIN_CHANNEL',
        defaultValue: 'https://raw.githubusercontent.com/still-app/still-plugins/main/catalog.json',
      );
      if (official.isNotEmpty)
        _channels.add(normalizeChannel(official).toString());
    }
  }

  Future<void> _save() => bridge.request('set_setting', {
    'key': 'plugins.updates',
    'value': jsonEncode({
      'channels': _channels,
      'origins': _origins,
      if (_dismissedBundled.isNotEmpty)
        'dismissed_bundled': (_dismissedBundled.toList()..sort()),
      'automatic': automatic,
      'last_check': lastCheck?.toUtc().toIso8601String(),
      'last_check_failed': _lastCheckFailed,
    }),
  });

  Future<void> markBundledDismissed(String pluginId) async {
    if (_dismissedBundled.add(pluginId)) {
      await _save();
    }
  }

  Future<void> onPluginUninstalled(String pluginId) async {
    _lastListedPlugins = null;
    final removedOrigin = _origins.remove(pluginId) != null;
    final dismissed = _dismissedBundled.add(pluginId);
    if (removedOrigin || dismissed) {
      await _save();
    }
  }

  Future<void> configure({List<String>? channels, bool? enabled}) async {
    if (busy) return;
    final next = channels
        ?.map((url) => normalizeChannel(url).toString())
        .toSet()
        .toList();
    final oldChannels = List<String>.of(_channels);
    final oldOrigins = Map<String, String>.of(_origins);
    final oldAutomatic = automatic;
    final oldCheck = lastCheck;
    busy = true;
    _operation = Completer<void>();
    _notify();
    try {
      if (next != null) {
        _channels
          ..clear()
          ..addAll(next);
        _origins.removeWhere((_, origin) => !_channels.contains(origin));
        lastCheck = null;
        catalog = const [];
        catalogIssues = const [];
      }
      if (enabled != null) automatic = enabled;
      await _save();
    } catch (_) {
      _channels
        ..clear()
        ..addAll(oldChannels);
      _origins
        ..clear()
        ..addAll(oldOrigins);
      automatic = oldAutomatic;
      lastCheck = oldCheck;
      rethrow;
    } finally {
      busy = false;
      _operation?.complete();
      _operation = null;
      _notify();
    }
  }

  /// Browsing only reads catalogs. It never installs packages or fetches images.
  /// Channel order applies to new packages; installed publishers stay pinned.
  Future<void> browse() async {
    if (busy) await pending;
    if (_disposed || busy || !bridge.available) return;
    busy = true;
    waitingForWifi = false;
    _operation = Completer<void>();
    _notify();
    final entries = <String, PluginCatalogEntry>{};
    final failures = <String>[];
    void append(Map value, {String? channel, bool bundled = false}) {
      if (value['schema_version'] != 1 || value['plugins'] is! List) {
        throw const FormatException('Unsupported plugin channel');
      }
      for (final raw in (value['plugins'] as List).take(256)) {
        try {
          final entry = PluginCatalogEntry.fromJson(
            raw as Map,
            channel: channel,
            bundled: bundled,
          );
          final origin = _origins[entry.id];
          if (origin != null && origin != channel) continue;
          final existing = entries[entry.id];
          if (existing == null) {
            entries[entry.id] = entry;
          } else if ((existing.channel == null || entry.channel == null) &&
              _newer(entry.version, existing.version)) {
            entries[entry.id] = entry.withFallbackPresentation(existing);
          } else {
            entries[entry.id] = existing.withFallbackPresentation(entry);
          }
        } catch (error) {
          failures.add(
            '${channel ?? (bundled ? 'Bundled plugins' : 'Application packages')}: $error',
          );
        }
      }
    }

    try {
      for (final channel in _channels) {
        if (_aborted || _disposed) break;
        try {
          final bytes = await _download(normalizeChannel(channel), 1024 * 1024);
          if (bytes.length > 1024 * 1024) {
            throw const FormatException('Channel too large');
          }
          append(jsonDecode(utf8.decode(bytes)) as Map, channel: channel);
        } on WifiRequired {
          waitingForWifi = true;
          break;
        } catch (error) {
          failures.add('$channel: $error');
        }
      }
      final local = File('${_packages.path}/catalog.json');
      if (await local.exists()) {
        try {
          if (await local.length() > 1024 * 1024) {
            throw const FormatException('Channel too large');
          }
          append(jsonDecode(await local.readAsString()) as Map);
        } catch (error) {
          failures.add('Application packages: $error');
        }
      }
      if (_browseBundledAssets) {
        String? bundledRaw;
        try {
          bundledRaw = await _assets.loadString(
            'assets/bundled-plugins/catalog.json',
          );
        } catch (_) {
          bundledRaw = null;
        }
        if (bundledRaw != null) {
          try {
            if (bundledRaw.length > 1024 * 1024) {
              throw const FormatException('Channel too large');
            }
            append(jsonDecode(bundledRaw) as Map, bundled: true);
          } catch (error) {
            failures.add('Bundled plugins: $error');
          }
        }
      }
      catalog = List.unmodifiable(entries.values);
      catalogIssues = List.unmodifiable(failures);
    } finally {
      busy = false;
      _operation?.complete();
      _operation = null;
      _notify();
    }
  }

  Future<Directory> _stagePackage(
    String id,
    Map files,
    Future<List<int>> Function(String, int) read,
  ) async {
    final staging = await Directory(paths.temporary)
        .createTemp('plugin-update-');
    try {
      await Future.wait([
        for (final file in _fileLimits.entries)
          () async {
            final checksum = files[file.key];
            if (checksum is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum)) {
              throw const FormatException('Missing package checksum');
            }
            final bytes = await read('$id/${file.key}', file.value);
            if (bytes.length > file.value ||
                sha256.convert(bytes).toString() != checksum) {
              throw FormatException('Package checksum mismatch: ${file.key}');
            }
            await File('${staging.path}/${file.key}').writeAsBytes(bytes);
          }(),
      ]);
      final i18nKeys = [
        for (final key in files.keys)
          if (key is String && pluginI18nFilePattern.hasMatch(key)) key,
      ]..sort();
      if (i18nKeys.length > maxPluginI18nFiles) {
        throw const FormatException('Too many plugin i18n files');
      }
      if (i18nKeys.isNotEmpty) {
        await Directory('${staging.path}/i18n').create(recursive: true);
        await Future.wait([
          for (final key in i18nKeys)
            () async {
              final checksum = files[key];
              if (checksum is! String ||
                  !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum)) {
                throw const FormatException('Invalid i18n file checksum');
              }
              final bytes = await read('$id/$key', maxPluginI18nBytes);
              if (bytes.length > maxPluginI18nBytes ||
                  sha256.convert(bytes).toString() != checksum) {
                throw FormatException('Package checksum mismatch: $key');
              }
              await File('${staging.path}/$key').writeAsBytes(bytes);
            }(),
        ]);
      }
      return staging;
    } catch (_) {
      await _deleteStaging(staging);
      rethrow;
    }
  }

  /// Explicit installation only. Automatic checks continue to upgrade installed
  /// packages only, and a successful selection pins its originating channel.
  Future<void> install(PluginCatalogEntry entry) async {
    if (busy || _disposed || !bridge.available) {
      throw StateError('Plugin installation is unavailable');
    }
    if (!catalog.contains(entry) ||
        entry.channel != null && !_channels.contains(entry.channel)) {
      throw StateError('Plugin channels changed; refresh the catalog');
    }
    busy = true;
    _operation = Completer<void>();
    _notify();
    Directory? staging;
    try {
      _lastListedPlugins = null;
      final url = entry.channel == null
          ? null
          : normalizeChannel(entry.channel!);
      staging = await _stagePackage(entry.id, entry.files, (path, max) async {
        if (url != null) return _download(url.resolve(path), max);
        if (entry.bundled) {
          final bytes = await _assets.load('assets/bundled-plugins/$path');
          if (bytes.lengthInBytes > max) {
            throw const FormatException('Package file too large');
          }
          return bytes.buffer.asUint8List(
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          );
        }
        final file = File('${_packages.path}/$path');
        if (await file.length() > max) {
          throw const FormatException('Package file too large');
        }
        return file.readAsBytes();
      });
      await _install({
        'command': 'install_plugin',
        'package': staging.path,
        'id': entry.id,
        'version': entry.version,
      });
      final clearedDismissal = _dismissedBundled.remove(entry.id);
      if (entry.channel != null) {
        _origins[entry.id] = entry.channel!;
        await _save();
      } else if (clearedDismissal) {
        await _save();
      }
    } on WifiRequired {
      waitingForWifi = true;
      rethrow;
    } finally {
      try {
        if (staging != null) await _deleteStaging(staging);
      } finally {
        busy = false;
        _operation?.complete();
        _operation = null;
        _notify();
      }
    }
  }

  /// Downloads run independently of the gallery. Only the injected installation
  /// callback takes the source operation lock. Local application packages are
  /// checked even with remote updates disabled.
  Future<int> check({bool force = false, bool remote = true}) async {
    if (busy || !bridge.available) return 0;
    waitingForWifi = false;
    busy = true;
    _operation = Completer<void>();
    final failures = <String>[];
    var updated = 0;
    _notify();
    try {
      _lastListedPlugins = null;
      final listed = await bridge.request('list_source_plugins') as Map;
      _lastListedPlugins = listed.cast<String, Object?>();
      final installed = <String, Map>{
        for (final plugin in listed['plugins'] as List)
          (plugin as Map)['manifest']['id'] as String:
              plugin['manifest'] as Map,
      };
      Future<void> applyCatalog(
        Map catalog,
        Future<List<int>> Function(String, int) read, {
        String? channel,
        bool bundled = false,
        Set<String>? claimed,
      }) async {
        if (catalog['schema_version'] != 1 || catalog['plugins'] is! List)
          throw const FormatException('Unsupported plugin channel');
        for (final raw in (catalog['plugins'] as List).take(256)) {
          String? id;
          try {
            final entry = raw as Map;
            id = entry['id'] as String;
            if (!RegExp(r'^[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+$').hasMatch(id) ||
                id.length > 128)
              throw const FormatException('Invalid plugin id');
            if (claimed != null && !claimed.add(id)) continue;
            final previous = installed[id];
            if (channel == null && _origins.containsKey(id)) continue;
            final bootstrap =
                bundled &&
                (entry['builtin'] == true || !_dismissedBundled.contains(id));
            if (previous == null && !bootstrap) continue;
            if (channel != null &&
                _origins[id] != null &&
                _origins[id] != channel)
              continue;
            final version = entry['version'] as String;
            if (previous != null &&
                !_newer(version, previous['version'] as String))
              continue;
            final files = entry['files'] as Map;
            final staging = await _stagePackage(id, files, read);
            try {
              final result = await _install({
                'command': previous == null
                    ? 'install_plugin'
                    : 'update_plugin',
                'package': staging.path,
                if (previous != null) ...{
                  'id': id,
                  'previous_version': previous['version'],
                  'version': version,
                  'allow_new_permissions': channel == null,
                },
              }) as Map;
              installed[id] = (result['descriptor'] as Map)['manifest'] as Map;
              updated++;
              if (channel != null) {
                _origins[id] = channel;
                // Persist publisher affinity after each successful package,
                // including when a later package fails or the app is closed.
                await _save();
              }
            } finally {
              await _deleteStaging(staging);
            }
          } on WifiRequired {
            rethrow;
          } catch (error) {
            failures.add(
              '${channel ?? 'Application packages'} · ${id ?? 'catalog'}: $error',
            );
          }
        }
      }

      if (bridge is NativeCoreBridge) {
        try {
          final catalog = jsonDecode(
            await _assets.loadString('assets/bundled-plugins/catalog.json'),
          ) as Map;
          await applyCatalog(catalog, (path, max) async {
            final bytes = await _assets.load('assets/bundled-plugins/$path');
            return bytes.buffer.asUint8List(
              bytes.offsetInBytes,
              bytes.lengthInBytes,
            );
          }, bundled: true);
        } catch (error) {
          failures.add('Bundled plugins: $error');
        }
      }
      final localCatalog = File('${_packages.path}/catalog.json');
      if (await localCatalog.exists()) {
        try {
          final catalog = jsonDecode(await localCatalog.readAsString()) as Map;
          await applyCatalog(catalog, (path, max) async {
            final file = File('${_packages.path}/$path');
            if (await file.length() > max)
              throw const FormatException('Package file too large');
            return file.readAsBytes();
          });
        } catch (error) {
          failures.add('Application packages: $error');
        }
      }
      final due =
          lastCheck == null ||
          _now().difference(lastCheck!) >=
              (_lastCheckFailed
                  ? const Duration(minutes: 15)
                  : const Duration(hours: 6));
      if (remote &&
          _channels.isNotEmpty &&
          (automatic || force) &&
          (force || due)) {
        final claimed = <String>{};
        for (final channel in _channels) {
          if (_aborted || _disposed) break;
          try {
            final url = normalizeChannel(channel);
            final bytes = await _download(url, 1024 * 1024);
            if (bytes.length > 1024 * 1024)
              throw const FormatException('Channel too large');
            final catalog = jsonDecode(utf8.decode(bytes)) as Map;
            // A pinned publisher is eligible even when a higher-priority
            // channel also happens to carry this plugin id.
            final eligible = {
              ...catalog,
              'plugins': [
                for (final entry in catalog['plugins'] as List)
                  if (_origins[(entry as Map)['id']] == null ||
                      _origins[entry['id']] == channel)
                    entry,
              ],
            };
            await applyCatalog(
              eligible,
              (path, max) => _download(url.resolve(path), max),
              channel: channel,
              claimed: claimed,
            );
          } on WifiRequired {
            waitingForWifi = true;
            break;
          } catch (error) {
            failures.add('$channel: $error');
          }
        }
        // Failed channels retry in 15 minutes, successful checks in six hours.
        lastCheck = _now();
        _lastCheckFailed = failures.isNotEmpty || waitingForWifi;
        await _save();
      }
    } finally {
      if (updated > 0) _lastListedPlugins = null;
      issues = List.unmodifiable(failures);
      busy = false;
      _operation?.complete();
      _operation = null;
      _notify();
    }
    return updated;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    abortNetwork();
    super.dispose();
  }
}

const _fileLimits = {
  'plugin.toml': 64 * 1024,
  'plugin.wasm': 16 * 1024 * 1024,
  'logo.png': 256 * 1024,
  'README.md': 1024 * 1024,
};

bool _newer(String candidate, String current) {
  List<int>? parse(String value) =>
      RegExp(r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')
          .firstMatch(value)
          ?.groups([1, 2, 3])
          .map((part) => int.parse(part!))
          .toList();
  final next = parse(candidate), old = parse(current);
  if (next == null || old == null) return false;
  for (var i = 0; i < 3; i++) {
    if (next[i] != old[i]) return next[i] > old[i];
  }
  return false;
}

/// GitHub file links are accepted directly; the channel also works on any
/// ordinary HTTPS static host. No account token, cookies or source secrets go out.
Uri normalizeChannel(String value) {
  var url = Uri.parse(value.trim());
  if (url.scheme != 'https' ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      url.hasQuery ||
      url.hasFragment ||
      url.port != 443)
    throw const FormatException('Use a public HTTPS catalog.json URL');
  if (url.host == 'github.com' &&
      url.pathSegments.length >= 5 &&
      url.pathSegments[2] == 'blob') {
    final parts = url.pathSegments.toList()..removeAt(2);
    url = Uri.https('raw.githubusercontent.com', parts.join('/'));
  }
  if (!url.path.endsWith('/catalog.json'))
    throw const FormatException('The channel URL must end in /catalog.json');
  return url;
}

Future<List<int>> downloadChannelFile(
  Uri url,
  int maxBytes, {
  String? proxyUrl,
  Set<HttpClient>? activeClients,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  activeClients?.add(client);
  final proxy = proxyUrl != null && proxyUrl.trim().isNotEmpty
      ? Uri.tryParse(proxyUrl.trim())
      : null;
  if (proxy != null &&
      (proxy.scheme == 'http' || proxy.scheme == 'https') &&
      proxy.host.isNotEmpty) {
    final port = proxy.hasPort
        ? proxy.port
        : (proxy.scheme == 'https' ? 443 : 80);
    client.findProxy = (_) => 'PROXY ${proxy.host}:$port';
  }
  final deadline = Timer(
    const Duration(seconds: 90),
    () => client.close(force: true),
  );
  try {
    if (url.scheme != 'https' || url.userInfo.isNotEmpty)
      throw const FormatException('HTTPS required');
    final request = await client
        .getUrl(url)
        .timeout(const Duration(seconds: 15));
    request.followRedirects = false;
    request.headers.set(HttpHeaders.userAgentHeader, 'Still-Plugin-Updater/1');
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode != 200 || response.contentLength > maxBytes)
      throw HttpException(
        'Channel returned ${response.statusCode} or oversized content',
        uri: url,
      );
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      if (bytes.length + chunk.length > maxBytes)
        throw const FormatException('Channel file too large');
      bytes.addAll(chunk);
    }
    return bytes;
  } finally {
    deadline.cancel();
    activeClients?.remove(client);
    client.close(force: true);
  }
}
