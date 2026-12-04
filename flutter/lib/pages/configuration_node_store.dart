import 'dart:convert';

import '../widgets.dart';

class ConfigurationNodeStore extends ChangeNotifier {
  ConfigurationNodeStore(this.box, this.profile);
  final BoxController box;
  final Json profile;
  Json root = {};
  String revision = '';
  String? error;
  bool ready = false, loading = false, _disposed = false;
  int _generation = 0;

  void _receive(Json data) {
    root = json(jsonDecode(data['formatted'] as String));
    revision = data['revision'] as String;
    ready = true;
  }

  Future<void> load() async {
    if (_disposed) return;
    final generation = ++_generation;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final data = json(await box.configurationConfig(profile['id']));
      if (!_disposed && generation == _generation) _receive(data);
    } catch (failure) {
      if (!_disposed && generation == _generation) {
        error = BoxController.describe(failure);
      }
    } finally {
      if (!_disposed && generation == _generation) {
        loading = false;
        notifyListeners();
      }
    }
  }

  dynamic value(List<String> path) {
    dynamic result = root;
    for (final key in path) {
      if (result is! Map) return null;
      result = result[key];
    }
    return result;
  }

  List<Json> entries(List<String> path) => rows(value(path));

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
