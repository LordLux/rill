import 'dart:convert';
import 'dart:io';

import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// Initialises a recoverable Windows SharedPreferences store before the app
/// makes its first preference read. The separate backup is refreshed after
/// every successful legacy-store mutation.
Future<void> initializePreferencesBackup() async {
  if (!Platform.isWindows) return;

  final supportPath = await PathProviderWindows().getApplicationSupportPath();
  if (supportPath == null) {
    throw StateError('Could not locate the Windows application support directory');
  }

  final backup = await PreferencesBackup.open(Directory(supportPath));
  SharedPreferencesStorePlatform.instance = backup.wrap(SharedPreferencesStorePlatform.instance);
}

/// Keeps the Windows SharedPreferences JSON file recoverable.
///
/// `shared_preferences_windows` writes directly to its primary file. A crash
/// during that write can truncate it; this class restores the last complete
/// copy before the plugin gets a chance to decode the primary on startup.
class PreferencesBackup {
  PreferencesBackup._(this.primary, this.backup);

  static const String _primaryName = 'shared_preferences.json';
  static const String _backupName = 'shared_preferences.json.bak';

  final File primary;
  final File backup;

  static Future<PreferencesBackup> open(Directory directory) async {
    await directory.create(recursive: true);
    final service = PreferencesBackup._(
      File('${directory.path}${Platform.pathSeparator}$_primaryName'),
      File('${directory.path}${Platform.pathSeparator}$_backupName'),
    );
    await service._prepare();
    return service;
  }

  SharedPreferencesStorePlatform wrap(SharedPreferencesStorePlatform delegate) => _BackupStore(delegate, this);

  Future<void> _prepare() async {
    final primaryExisted = await primary.exists();
    final backupExisted = await backup.exists();
    final primaryBytes = await _readValidJson(primary);
    if (primaryBytes != null) {
      // The primary is authoritative when valid; this also seeds a backup on
      // first launch and catches a write completed just before a prior crash.
      await _replace(backup, primaryBytes);
      return;
    }

    final backupBytes = await _readValidJson(backup);
    if (primaryExisted) await _preserveDamaged(primary);
    if (backupBytes != null) {
      await _replace(primary, backupBytes);
      stderr.writeln('rill: restored shared preferences from the backup');
      return;
    }

    if (backupExisted) await _preserveDamaged(backup);
    await _replace(primary, utf8.encode('{}'));
    await _replace(backup, utf8.encode('{}'));
    if (primaryExisted || backupExisted) {
      stderr.writeln('rill: preferences were missing or corrupt; starting with defaults');
    }
  }

  Future<void> _refresh() async {
    final bytes = await _readValidJson(primary);
    if (bytes == null) {
      throw const FormatException('The preferences primary was not valid JSON after a write');
    }
    await _replace(backup, bytes);
  }

  Future<List<int>?> _readValidJson(File file) async {
    if (!await file.exists()) return null;
    try {
      final bytes = await file.readAsBytes();
      final decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map ? bytes : null;
    } on Object {
      return null;
    }
  }

  Future<void> _preserveDamaged(File file) async {
    final name = '${file.path}.corrupt-${DateTime.now().toUtc().microsecondsSinceEpoch}';
    await file.rename(name);
  }

  /// Writes to a sibling temporary file first. The destination is only replaced
  /// after the complete new contents have reached disk.
  Future<void> _replace(File destination, List<int> bytes) async {
    final temporary = File('${destination.path}.tmp-${DateTime.now().toUtc().microsecondsSinceEpoch}');
    await temporary.writeAsBytes(bytes, flush: true);
    if (await destination.exists()) await destination.delete();
    await temporary.rename(destination.path);
  }
}

class _BackupStore extends SharedPreferencesStorePlatform {
  _BackupStore(this._delegate, this._backup);

  final SharedPreferencesStorePlatform _delegate;
  final PreferencesBackup _backup;
  Future<void> _backupTail = Future<void>.value();

  Future<void> _refreshBackup() {
    _backupTail = _backupTail.then((_) => _backup._refresh());
    _backupTail = _backupTail.catchError((Object error) {
      stderr.writeln('rill: could not refresh preferences backup: $error');
    });
    return _backupTail;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final saved = await _delegate.setValue(valueType, key, value);
    if (saved) await _refreshBackup();
    return saved;
  }

  @override
  Future<bool> remove(String key) async {
    final saved = await _delegate.remove(key);
    if (saved) await _refreshBackup();
    return saved;
  }

  @override
  Future<bool> clear() async {
    final saved = await _delegate.clear();
    if (saved) await _refreshBackup();
    return saved;
  }

  @override
  Future<bool> clearWithPrefix(String prefix) async {
    return clearWithParameters(ClearParameters(filter: PreferencesFilter(prefix: prefix)));
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final saved = await _delegate.clearWithParameters(parameters);
    if (saved) await _refreshBackup();
    return saved;
  }

  @override
  Future<Map<String, Object>> getAll() => _delegate.getAll();

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) => getAllWithParameters(GetAllParameters(filter: PreferencesFilter(prefix: prefix)));

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) => _delegate.getAllWithParameters(parameters);
}
