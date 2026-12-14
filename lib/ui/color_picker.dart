import 'package:flutter/material.dart';

import '../l10n.dart';
import 'theme.dart';

const _palette = <int>[
  0xFF000000, 0xFFFFFFFF, 0xFF3A3A3A, 0xFF8C8C8C, 0xFFD9D9D9,
  0xFFE53935, 0xFFFF7043, 0xFFFFB300, 0xFFFDD835, 0xFF7CB342,
  0xFF00897B, 0xFF00ACC1, 0xFF1E88E5, 0xFF3949AB, 0xFF8E24AA,
  0xFFD81B60, 0xFF6D4C41, 0xFFFFF3E0, 0xFFFCE4EC, 0xFFE3F2FD,
];

/// Simple palette + hex colour picker. Returns ARGB or null.
Future<int?> pickColor(BuildContext context, int current) {
  final hex = TextEditingController(
      text: (current & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase());
  return showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.tr('pickColor')),
      content: SizedBox(
        width: 300,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final c in _palette)
              GestureDetector(
                onTap: () => Navigator.pop(ctx, c),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Color(c),
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: c == current ? AppColors.accent2 : AppColors.border,
                        width: c == current ? 3 : 1),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 14),
          TextField(
            controller: hex,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(prefixText: '#', labelText: 'HEX'),
            maxLength: 6,
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('cancel'))),
        FilledButton(
          onPressed: () {
            final v = int.tryParse(hex.text.trim(), radix: 16);
            Navigator.pop(ctx, v == null ? null : 0xFF000000 | (v & 0xFFFFFF));
          },
          child: Text(ctx.tr('ok')),
        ),
      ],
    ),
  );
}
