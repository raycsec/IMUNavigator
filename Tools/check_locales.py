import json
import re
from pathlib import Path

def read(path):
    table={}
    for line in path.read_text(encoding='utf-8-sig').splitlines():
        name, text = (json.loads(p) for p in line.rstrip(';').split(' = ',1))
        assert name not in table and text, name
        table[name] = text
    return table

def placeholders(s):
    return sorted(re.findall(r'%(?:[+\-0-9.]*)(?:lld|d|f|@|%)',s))

for root in [Path('IMUNavigator'),Path('INSLiveActivity')]:
    def check(table):
        a,b = [read(root/(lang+'.lproj')/(table+'.strings')) for lang in ('en','zh-Hans')]
        assert a.keys()==b.keys(),str(a.keys() ^ b.keys())
        for key,text in a.items():
            assert placeholders(key)==placeholders(text)==placeholders(b[key]),key
            assert not re.search(r'[\u4e00-\u9fff]',text), key
        return a
    pairs=check('Localizable')
    paths=list(root.rglob('*.swift'))
    if root.name=='INSLiveActivity':
        paths+=list(Path('IMUNavigator/Shared').glob('*.swift'))
    else:
        assert len(check('InfoPlist'))>=6
    for path in paths:
        for key in re.findall(r'"([^"\n]*[\u4e00-\u9fff][^"\n]*)"',path.read_text(encoding='utf-8-sig')):
            assert key in pairs,(path,key)
    print('PASS',root.name,len(pairs),'bilingual strings')
