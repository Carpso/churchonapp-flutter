from pathlib import Path
p = Path('lib/features/connect/presentation/ministries_screen.dart')
s = p.read_text(encoding='utf-8')

anchor = "import 'package:flutter/material.dart';"
if "premium_ui.dart" not in s:
    s = s.replace(anchor, anchor + "\nimport '../../../core/widgets/premium_ui.dart';", 1)

start_marker = "            return Container(\n              margin: const EdgeInsets.only(bottom: 12),"
end_marker = "\n          },\n        );\n      },\n    );\n  }"
start = s.find(start_marker)
assert start > 0, 'card start not found'
end = s.find(end_marker, start)
assert end > start, 'card end not found'

new_card = open('_tmp_card.txt', encoding='utf-8').read() if False else None
