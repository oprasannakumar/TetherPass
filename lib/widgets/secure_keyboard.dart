import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../theme/cyber_theme.dart';

/// Persists and broadcasts whether the scrambled Secure Keyboard is enabled.
class SecureKeyboardPrefs {
  static const _key = 'secure_keyboard_enabled';
  static const _storage = FlutterSecureStorage();
  static final ValueNotifier<bool> enabledNotifier = ValueNotifier<bool>(true);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final val = await _storage.read(key: _key);
      if (val != null) {
        enabledNotifier.value = val == 'true';
      }
    } catch (_) {}
  }

  static Future<void> setEnabled(bool enabled) async {
    enabledNotifier.value = enabled;
    _loaded = true;
    try {
      await _storage.write(key: _key, value: enabled.toString());
    } catch (_) {}
  }
}

enum _KeyboardMode { letters, numbers, symbols }

/// Opens the Cyber-Vault Scrambled Secure Keyboard as a modal bottom sheet.
/// Prevents the OS/system keyboard from appearing and scrambles all keys
/// using [Random.secure()] every time it opens.
Future<void> showSecureKeyboardSheet({
  required BuildContext context,
  required TextEditingController controller,
  VoidCallback? onSubmitted,
  String title = 'SECURE SCRAMBLED KEYBOARD',
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    builder: (ctx) => _SecureKeyboardSheet(
      controller: controller,
      title: title,
      onSubmitted: () {
        Navigator.of(ctx).pop();
        onSubmitted?.call();
      },
      onClose: () => Navigator.of(ctx).pop(),
    ),
  );
}

/// Drop-in password field that blocks the system keyboard and opens the
/// scrambled [SecureKeyboard] on tap.
class SecurePasswordField extends StatelessWidget {
  final TextEditingController controller;
  final bool obscureText;
  final String? hintText;
  final String? labelText;
  final String? errorText;
  final TextStyle? style;
  final InputDecoration? decoration;
  final VoidCallback? onSubmitted;
  final ValueChanged<String>? onChanged;
  final String keyboardTitle;
  final bool useSecureKeyboard;

  const SecurePasswordField({
    super.key,
    required this.controller,
    this.obscureText = true,
    this.hintText,
    this.labelText,
    this.errorText,
    this.style,
    this.decoration,
    this.onSubmitted,
    this.onChanged,
    this.keyboardTitle = 'SECURE SCRAMBLED KEYBOARD',
    this.useSecureKeyboard = true,
  });

  @override
  Widget build(BuildContext context) {
    SecureKeyboardPrefs.load();
    final baseDecoration = decoration ??
        InputDecoration(
          hintText: hintText,
          labelText: labelText,
          errorText: errorText,
        );

    return ValueListenableBuilder<bool>(
      valueListenable: SecureKeyboardPrefs.enabledNotifier,
      builder: (context, isSecureKeyboardEnabled, _) {
        if (!useSecureKeyboard || !isSecureKeyboardEnabled) {
          return TextField(
            controller: controller,
            obscureText: obscureText,
            style: style ??
                CyberTypography.mono(
                  color: Colors.white,
                  fontSize: 15,
                  letterSpacing: obscureText ? 4.0 : 1.5,
                ),
            decoration: baseDecoration,
            onChanged: onChanged,
            onSubmitted: (_) => onSubmitted?.call(),
          );
        }

        return TextField(
          controller: controller,
          obscureText: obscureText,
          readOnly: true,
          showCursor: true,
          enableInteractiveSelection: false,
          autocorrect: false,
          enableSuggestions: false,
          style: style ??
              CyberTypography.mono(
                color: Colors.white,
                fontSize: 15,
                letterSpacing: obscureText ? 4.0 : 1.5,
              ),
          decoration: baseDecoration,
          onTap: () async {
            FocusScope.of(context).unfocus();
            await showSecureKeyboardSheet(
              context: context,
              controller: controller,
              title: keyboardTitle,
              onSubmitted: onSubmitted,
            );
            onChanged?.call(controller.text);
          },
        );
      },
    );
  }
}

class _SecureKeyboardSheet extends StatefulWidget {
  final TextEditingController controller;
  final String title;
  final VoidCallback onSubmitted;
  final VoidCallback onClose;

  const _SecureKeyboardSheet({
    required this.controller,
    required this.title,
    required this.onSubmitted,
    required this.onClose,
  });

  @override
  State<_SecureKeyboardSheet> createState() => _SecureKeyboardSheetState();
}

class _SecureKeyboardSheetState extends State<_SecureKeyboardSheet> {
  final Random _rng = Random.secure();
  _KeyboardMode _mode = _KeyboardMode.letters;
  bool _isUpperCase = false;
  bool _autoScrambleOnTap = false;

  late List<String> _letters;
  late List<String> _digits;
  late List<String> _numSymbols;
  late List<String> _extSymbols;

  static const _baseLetters = [
    'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j',
    'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's', 't',
    'u', 'v', 'w', 'x', 'y', 'z',
  ];

  static const _baseDigits = ['0', '1', '2', '3', '4', '5', '6', '7', '8', '9'];

  static const _baseNumSymbols = [
    '!', '@', '#', '\$', '%', '^', '&', '*', '(', ')',
    '-', '_', '=', '+', '/', '?',
  ];

  static const _baseExtSymbols = [
    '[', ']', '{', '}', ';', ':', '\'', '"', ',', '.',
    '<', '>', '\\', '|', '~', '`', '!', '@', '#', '\$',
    '%', '^', '&', '*', '(', ')',
  ];

  @override
  void initState() {
    super.initState();
    _scrambleAll();
  }

  void _scrambleAll() {
    _letters = List<String>.from(_baseLetters)..shuffle(_rng);
    _digits = List<String>.from(_baseDigits)..shuffle(_rng);
    _numSymbols = List<String>.from(_baseNumSymbols)..shuffle(_rng);
    _extSymbols = List<String>.from(_baseExtSymbols)..shuffle(_rng);
  }

  void _insertChar(String char) {
    HapticFeedback.lightImpact();
    final text = widget.controller.text;
    final selection = widget.controller.selection;
    final int start = selection.isValid ? selection.start : text.length;
    final int end = selection.isValid ? selection.end : text.length;
    final newText = text.replaceRange(start, end, char);
    widget.controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + char.length),
    );
    if (_autoScrambleOnTap) {
      setState(_scrambleAll);
    }
  }

  void _backspace() {
    HapticFeedback.selectionClick();
    final text = widget.controller.text;
    if (text.isEmpty) return;
    final selection = widget.controller.selection;
    final int start = selection.isValid ? selection.start : text.length;
    final int end = selection.isValid ? selection.end : text.length;

    if (start != end) {
      final newText = text.replaceRange(start, end, '');
      widget.controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: start),
      );
    } else if (start > 0) {
      final newText = text.replaceRange(start - 1, start, '');
      widget.controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: start - 1),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    return Container(
      decoration: BoxDecoration(
        color: CyberColors.obsidianBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(color: CyberColors.laserCyan.withValues(alpha: 0.45), width: 1.5),
        ),
        boxShadow: [
          BoxShadow(
            color: CyberColors.laserCyan.withValues(alpha: 0.12),
            blurRadius: 24,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(8, 10, 8, 10 + bottomPadding),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header bar
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                const Icon(Icons.shield_rounded, color: CyberColors.electricMint, size: 15),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    widget.title,
                    style: CyberTypography.mono(
                      color: CyberColors.electricMint,
                      fontSize: 9.5,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.4,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                // Auto-scramble per tap toggle
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _autoScrambleOnTap = !_autoScrambleOnTap),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                    decoration: BoxDecoration(
                      color: _autoScrambleOnTap
                          ? CyberColors.electricMint.withValues(alpha: 0.18)
                          : CyberColors.elevatedSurface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _autoScrambleOnTap
                            ? CyberColors.electricMint.withValues(alpha: 0.6)
                            : Colors.white12,
                      ),
                    ),
                    child: Text(
                      _autoScrambleOnTap ? 'AUTO: ON' : 'AUTO: OFF',
                      style: CyberTypography.mono(
                        color: _autoScrambleOnTap ? CyberColors.electricMint : CyberColors.textMuted,
                        fontSize: 8.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                // Manual reshuffle button
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    HapticFeedback.mediumImpact();
                    setState(_scrambleAll);
                  },
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: CyberColors.laserCyan.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: CyberColors.laserCyan.withValues(alpha: 0.35)),
                    ),
                    child: const Icon(Icons.shuffle_rounded, color: CyberColors.laserCyan, size: 16),
                  ),
                ),
                const SizedBox(width: 6),
                // Turn off scrambled keyboard & switch to system keyboard
                Tooltip(
                  message: 'Switch to System Keyboard',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () async {
                      HapticFeedback.lightImpact();
                      await SecureKeyboardPrefs.setEnabled(false);
                      widget.onClose();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: CyberColors.elevatedSurface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.keyboard_alt_outlined, color: CyberColors.textMuted, size: 12),
                          const SizedBox(width: 3),
                          Text(
                            'SYS',
                            style: CyberTypography.mono(
                              color: CyberColors.textMuted,
                              fontSize: 8.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: widget.onClose,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: CyberColors.elevatedSurface,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.keyboard_hide_rounded, color: CyberColors.textMuted, size: 16),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          if (_mode == _KeyboardMode.letters) ...[
            _buildKeyRow(_letters.sublist(0, 10)),
            const SizedBox(height: 6),
            _buildKeyRow(_letters.sublist(10, 19), horizontalPadding: 14),
            const SizedBox(height: 6),
            Row(
              children: [
                _buildActionKey(
                  icon: _isUpperCase ? Icons.arrow_upward_rounded : Icons.north_rounded,
                  isActive: _isUpperCase,
                  flex: 15,
                  onTap: () => setState(() => _isUpperCase = !_isUpperCase),
                ),
                const SizedBox(width: 4),
                ..._letters.sublist(19, 26).map((c) => _buildCharKey(c, flex: 10)),
                const SizedBox(width: 4),
                _buildActionKey(
                  icon: Icons.backspace_outlined,
                  flex: 15,
                  onTap: _backspace,
                ),
              ],
            ),
          ] else if (_mode == _KeyboardMode.numbers) ...[
            _buildKeyRow(_digits),
            const SizedBox(height: 6),
            _buildKeyRow(_numSymbols.sublist(0, 8)),
            const SizedBox(height: 6),
            Row(
              children: [
                ..._numSymbols.sublist(8, 16).map((c) => _buildCharKey(c, flex: 10)),
                const SizedBox(width: 4),
                _buildActionKey(
                  icon: Icons.backspace_outlined,
                  flex: 15,
                  onTap: _backspace,
                ),
              ],
            ),
          ] else ...[
            _buildKeyRow(_extSymbols.sublist(0, 10)),
            const SizedBox(height: 6),
            _buildKeyRow(_extSymbols.sublist(10, 19)),
            const SizedBox(height: 6),
            Row(
              children: [
                ..._extSymbols.sublist(19, 26).map((c) => _buildCharKey(c, flex: 10)),
                const SizedBox(width: 4),
                _buildActionKey(
                  icon: Icons.backspace_outlined,
                  flex: 15,
                  onTap: _backspace,
                ),
              ],
            ),
          ],

          const SizedBox(height: 6),
          // Bottom control row
          Row(
            children: [
              _buildModeKey(
                label: _mode == _KeyboardMode.letters ? '123' : 'ABC',
                flex: 18,
                onTap: () => setState(() {
                  _mode = _mode == _KeyboardMode.letters
                      ? _KeyboardMode.numbers
                      : _KeyboardMode.letters;
                }),
              ),
              const SizedBox(width: 4),
              _buildModeKey(
                label: _mode == _KeyboardMode.symbols ? '123' : '#+=',
                flex: 15,
                onTap: () => setState(() {
                  _mode = _mode == _KeyboardMode.symbols
                      ? _KeyboardMode.numbers
                      : _KeyboardMode.symbols;
                }),
              ),
              const SizedBox(width: 4),
              Expanded(
                flex: 42,
                child: _KeyButton(
                  onTap: () => _insertChar(' '),
                  child: Text(
                    'SPACE',
                    style: CyberTypography.mono(
                      color: CyberColors.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                flex: 25,
                child: _KeyButton(
                  backgroundColor: CyberColors.electricMint.withValues(alpha: 0.2),
                  borderColor: CyberColors.electricMint.withValues(alpha: 0.7),
                  onTap: () {
                    HapticFeedback.mediumImpact();
                    widget.onSubmitted();
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.check_rounded, color: CyberColors.electricMint, size: 16),
                      const SizedBox(width: 4),
                      Text(
                        'DONE',
                        style: CyberTypography.mono(
                          color: CyberColors.electricMint,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKeyRow(List<String> keys, {double horizontalPadding = 0}) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
      child: Row(
        children: [
          for (int i = 0; i < keys.length; i++) ...[
            if (i > 0) const SizedBox(width: 4),
            _buildCharKey(keys[i], flex: 10),
          ],
        ],
      ),
    );
  }

  Widget _buildCharKey(String rawChar, {required int flex}) {
    final display = (_mode == _KeyboardMode.letters && _isUpperCase)
        ? rawChar.toUpperCase()
        : rawChar;
    return Expanded(
      flex: flex,
      child: _KeyButton(
        onTap: () => _insertChar(display),
        child: Text(
          display,
          style: CyberTypography.mono(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildActionKey({
    required IconData icon,
    required int flex,
    required VoidCallback onTap,
    bool isActive = false,
  }) {
    return Expanded(
      flex: flex,
      child: _KeyButton(
        backgroundColor: isActive
            ? CyberColors.laserCyan.withValues(alpha: 0.22)
            : CyberColors.elevatedSurface,
        borderColor: isActive ? CyberColors.laserCyan : Colors.white12,
        onTap: onTap,
        child: Icon(
          icon,
          color: isActive ? CyberColors.laserCyan : Colors.white70,
          size: 18,
        ),
      ),
    );
  }

  Widget _buildModeKey({
    required String label,
    required int flex,
    required VoidCallback onTap,
  }) {
    return Expanded(
      flex: flex,
      child: _KeyButton(
        backgroundColor: CyberColors.elevatedSurface,
        onTap: onTap,
        child: Text(
          label,
          style: CyberTypography.mono(
            color: CyberColors.laserCyan,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}

class _KeyButton extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  final Color? backgroundColor;
  final Color? borderColor;

  const _KeyButton({
    required this.child,
    required this.onTap,
    this.backgroundColor,
    this.borderColor,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: backgroundColor ?? const Color(0xFF1A2230),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        splashColor: CyberColors.laserCyan.withValues(alpha: 0.25),
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: borderColor ?? Colors.white10),
          ),
          child: child,
        ),
      ),
    );
  }
}
