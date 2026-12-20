from pathlib import Path
import re

names = set()
for target in ('IMUNavigator', 'INSLiveActivity'):
    for file in Path(target).rglob('*.swift'):
        for line in file.read_text(encoding='utf-8').splitlines():
            for part in re.findall(r'\b(?:systemName|systemImage|icon):\s*([^,)}]+)', line):
                names.update(re.findall(r'(?:^|[?:])\s*"([a-z0-9.]+)"', part))
            if re.search(r'\b(?:tool|preference|symbol|Image|Label|Button)\s*[(\:]', line):
                literals = re.findall(r'"([a-z][a-z0-9]*(?:\.[a-z0-9]+)+)"',line)
                names.update(x for x in literals if not x.startswith(('settings.', 'alignment.', 'com.')))
            names.update(re.findall(r'symbol:\s*"([a-z0-9.]+)"',line))
if not {'camera', 'scope', 'cube', 'record.circle', 'stop.fill', 'clock.fill'} <= names:
    raise SystemExit('SF Symbols inventory incomplete')
print(','.join(sorted(names)))
