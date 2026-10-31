import 'package:flutter/foundation.dart';

class ChatReadingState extends ChangeNotifier {
  bool collapseAll = false;
  final _overrides = <String, bool>{};
  bool collapsed(String id) => _overrides[id] ?? collapseAll;
  void toggleAll() {
    collapseAll = !collapseAll;
    _overrides.clear();
    notifyListeners();
  }

  void setCollapsed(String id, bool value) {
    _overrides[id] = value;
    notifyListeners();
  }

  void reset() {
    collapseAll = false;
    _overrides.clear();
    notifyListeners();
  }
}
