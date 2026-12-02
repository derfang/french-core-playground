import 'package:flutter/material.dart';

/// Quick-insert French diacritic & ligature bar for spelling quizzes and search
/// on Windows or English mobile keyboards.
class FrenchAccentBar extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback? onChanged;

  const FrenchAccentBar({
    super.key,
    required this.controller,
    this.onChanged,
  });

  static const List<String> accents = [
    'é', 'è', 'ê', 'ë', 'à', 'â', 'ç', 'ù', 'û', 'î', 'ï', 'ô', 'œ', '\''
  ];

  void _insertChar(String ch) {
    final text = controller.text;
    final sel = controller.selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    final next = text.replaceRange(start, end, ch);
    controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + ch.length),
    );
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      alignment: WrapAlignment.center,
      children: accents.map((ch) {
        return InkWell(
          onTap: () => _insertChar(ch),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            ),
            child: Text(
              ch,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}
