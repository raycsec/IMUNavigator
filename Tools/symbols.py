from pathlib import Path
import re

names = set()
for target in ('IMUNavigator', 'INSLiveActivity'):
    for file in Path(target).rglob('*.swift'):
        for line in file.read_text(encoding='utf-8').splitlines():
            line = re.sub(r'\.accessibilityIdentifier\(\s*"[^"]*"\s*\)', '', line)
            if re.search(r'\b(?:UIImage|Image)\(\s*(?:named:\s*)?"', line):
                if not any(x in line for x in ['Image("RaysecBrand")','UIImage(named:"RaysecBrand")','UIImage(named:"SponsorCode")']):
                    raise SystemExit(f"Unexpected custom image in {file.name}")
            for command in re.finditer(r'\b(?:tool|preference)\(([^)]+)\)',line):
                values = re.findall(r'"([^"]+)"',command.group(1))
                if values:
                    names.add(values[-1])
            for part in re.findall(r'\b(?:systemName|systemImage|icon):\s*([^,)}]+)', line):
                names.update(re.findall(r'(?:^|[?:])\s*"([a-z0-9.]+)"', part))
            if re.search(r'\b(?:tool|preference|symbol|Image|Label|Button)\s*[(\:]', line):
                literals = re.findall(r'"([a-z][a-z0-9]*(?:\.[a-z0-9]+)+)"',line)
                names.update(x for x in literals if not x.startswith(('settings.', 'alignment.', 'com.')))
            names.update(re.findall(r'symbol:\s*"([a-z0-9.]+)"',line))
# The privacy form uses an enum and a reusable capability row; verify those
# identifiers on the actual simulator as well, not only static Label literals.
privacy = Path("IMUNavigator/Views/PhonePrivacyView.swift").read_text()
palette = privacy.split("var symbol: String {",1)[1].split("\n    }",1)[0]
names.update(re.findall(r'case \.[A-Za-z]+: "([a-z0-9.]+)"',palette))
for line in privacy.splitlines():
    if line.strip().startswith("capability("):
        literal = re.search(r',"([a-z0-9.]+)"\)$',line.strip())
        if literal: names.add(literal.group(1))
if {'navigation.background', 'navigation.done'} & names:
    raise SystemExit('Accessibility IDs must be excluded from the SF Symbols inventory')
if any(n.startswith(('brain', 'cpu', 'memorychip')) for n in names):
    raise SystemExit('Do not use detailed hardware or anatomical glyphs')
if not {'chart.bar', 'bolt', 'doc.text', 'camera', 'scope', 'cube', 'record.circle', 'stop.fill', 'clock.fill'} <= names:
    raise SystemExit('SF Symbols inventory incomplete')
print(','.join(sorted(names)))
