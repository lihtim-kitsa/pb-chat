import 'package:flutter/material.dart';

class ThemeManager {
  static final ThemeManager _instance = ThemeManager._internal();
  factory ThemeManager() => _instance;
  ThemeManager._internal();

  // The available base colors from the user's palette
  static const List<Color> baseColors = [
    Color(0xFFEAFF7B), // Yellowish Green
    Color(0xFF00FFAB), // Teal / Mint
    Color(0xFF29BDC1), // Cyan
    Color(0xFFD84242), // Red
    Color(0xFF913F92), // Purple
    Color(0xFF949C44), // Olive Green (From original image)
  ];

  final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier(ThemeMode.light);
  final ValueNotifier<Color> primaryColorNotifier = ValueNotifier(baseColors[5]); // Default olive

  void toggleTheme() {
    themeModeNotifier.value = themeModeNotifier.value == ThemeMode.light 
        ? ThemeMode.dark 
        : ThemeMode.light;
  }

  void setPrimaryColor(Color color) {
    primaryColorNotifier.value = color;
  }
}
