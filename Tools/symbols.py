from pathlib import Path
import re

names = set()
for target in ('IMUNavigator', 'INSLiveActivity'):
    for file in Path(target).rglob('*.swift'):
        for line in file.read_text(encoding='utf-8').splitlines():
            for part in re.findall(r'\b(?:systemName|systemImage|icon):\s*([^,)}]+)', line):
                names.update(re.findall(r'(?:^|[?:])\s*"([a-z0-9.]+)"', part))
if not {'camera', 'scope', 'cube', 'record.circle', 'stop.fill', 'clock.fill'} <= names:
    raise SystemExit('SF Symbols inventory incomplete')
print(','.join(sorted(names)))
