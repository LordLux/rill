import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rill/data/preferences_backup.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('rill-preferences-');
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('recovers the last valid backup when the primary is corrupt', () async {
    final primary = File('${directory.path}${Platform.pathSeparator}shared_preferences.json');
    final backup = File('${primary.path}.bak');
    const saved = '{"flutter.audio_only_mode":true}';
    await primary.writeAsBytes(List<int>.filled(128, 0));
    await backup.writeAsString(saved);

    await PreferencesBackup.open(directory);

    expect(await primary.readAsString(), saved);
    expect(await backup.readAsString(), saved);
    expect(directory.listSync().where((entry) => entry.path.contains('.corrupt-')), hasLength(1));
  });

  test('starts with an empty store and preserves corrupt data when no backup exists', () async {
    final primary = File('${directory.path}${Platform.pathSeparator}shared_preferences.json');
    final damaged = List<int>.filled(128, 0);
    await primary.writeAsBytes(damaged);

    await PreferencesBackup.open(directory);

    expect(await primary.readAsString(), '{}');
    final preserved = directory.listSync().whereType<File>().where((file) => file.path.contains('.corrupt-')).single;
    expect(await preserved.readAsBytes(), damaged);
    expect(jsonDecode(await File('${primary.path}.bak').readAsString()), isEmpty);
  });

  test('creates an initial backup and refreshes it after a store mutation', () async {
    final primary = File('${directory.path}${Platform.pathSeparator}shared_preferences.json');
    await primary.writeAsString('{}');
    final service = await PreferencesBackup.open(directory);
    final store = _FileStore(primary);
    final wrapped = service.wrap(store);

    expect(await File('${primary.path}.bak').readAsString(), '{}');
    await wrapped.setValue('Bool', 'flutter.audio_only_mode', true);

    expect(jsonDecode(await File('${primary.path}.bak').readAsString()), {
      'flutter.audio_only_mode': true,
    });
  });

  test('leaves a valid primary unchanged and seeds its backup', () async {
    final primary = File('${directory.path}${Platform.pathSeparator}shared_preferences.json');
    const saved = '{"flutter.scroll_step_px":120}';
    await primary.writeAsString(saved);

    await PreferencesBackup.open(directory);

    expect(await primary.readAsString(), saved);
    expect(await File('${primary.path}.bak').readAsString(), saved);
  });
}

class _FileStore extends SharedPreferencesStorePlatform {
  _FileStore(this.file);

  final File file;

  Future<Map<String, Object>> _read() async => (jsonDecode(await file.readAsString()) as Map).cast<String, Object>();

  Future<bool> _write(Map<String, Object> values) async {
    await file.writeAsString(jsonEncode(values), flush: true);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final values = await _read();
    values[key] = value;
    return _write(values);
  }

  @override
  Future<bool> remove(String key) async {
    final values = await _read();
    values.remove(key);
    return _write(values);
  }

  @override
  Future<bool> clear() async => clearWithPrefix('flutter.');

  @override
  Future<bool> clearWithPrefix(String prefix) async {
    final values = await _read();
    values.removeWhere((key, _) => key.startsWith(prefix));
    return _write(values);
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    final values = await _read();
    final filter = parameters.filter;
    values.removeWhere((key, _) => key.startsWith(filter.prefix) && (filter.allowList == null || filter.allowList!.contains(key)));
    return _write(values);
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithPrefix('flutter.');

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) async {
    final values = await _read();
    values.removeWhere((key, _) => !key.startsWith(prefix));
    return values;
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) async {
    final values = await _read();
    final filter = parameters.filter;
    values.removeWhere((key, _) => !key.startsWith(filter.prefix) || (filter.allowList != null && !filter.allowList!.contains(key)));
    return values;
  }
}
