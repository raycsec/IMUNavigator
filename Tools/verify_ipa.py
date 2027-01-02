from pathlib import Path
from zipfile import ZipFile
import sys
import plistlib,struct
ipa = Path(sys.argv[1])
version = None
with ZipFile(ipa) as bundle:
    assert bundle.testzip() is None
    root='Payload/IMUNavigator.app/'
    assert any('RoNIN_Navigation.mlmodelc/' in n for n in bundle.namelist())
    assert any('TartanVelocity.mlmodelc/' in n for n in bundle.namelist())
    assert root+'TartanLicense.txt' in bundle.namelist()
    for base,suffix in [(root,''),(root+'PlugIns/INSLiveActivityExtension.appex/','.INSLiveActivity')]:
        info=plistlib.loads(bundle.read(base+'Info.plist'))
        for language in ("en","zh-Hans"):
            strings=base+language+".lproj/Localizable.strings"
            assert len(bundle.read(strings))>300,strings
            if not suffix: assert base+language+".lproj/InfoPlist.strings" in bundle.namelist()
        print(info['CFBundleIdentifier'],info['CFBundleShortVersionString'],info['CFBundleVersion'],info['MinimumOSVersion'])
        assert info['CFBundleIdentifier']=='com.raysec.IMUNavigator'+suffix
        values = (info['CFBundleShortVersionString'],info['CFBundleVersion'],info['MinimumOSVersion'])
        if version is None:
            version = values
        assert values == version
        macho=bundle.read(base+info['CFBundleExecutable'])
        assert struct.unpack_from('<II',macho)==(0xfeedfacf,0x100000c)
        offset=32
        for i in range(struct.unpack_from('<I',macho,16)[0]):
            command,size=struct.unpack_from('<II',macho,offset)
            assert command!=0x1d, 'signature command'
            offset+=size
        assert base+'embedded.mobileprovision' not in bundle.namelist()
        assert base+'_CodeSignature/CodeResources' not in bundle.namelist()
        if not suffix:
            if "--require-iphone-landscape" in sys.argv[2:]:
                orientations=info.get("UISupportedInterfaceOrientations~iphone",info.get("UISupportedInterfaceOrientations",[]))
                assert {"UIInterfaceOrientationPortrait","UIInterfaceOrientationLandscapeLeft","UIInterfaceOrientationLandscapeRight"} <= set(orientations), orientations
            assert set(info.get('UIBackgroundModes',[])) == {'location','audio'}, 'Unexpected background modes'
            assert info.get('NSSupportsLiveActivities') is True, 'Live Activities missing'
            assert info['CFBundleIcons']['CFBundlePrimaryIcon']['CFBundleIconName']=='AppIcon'
            assert any(n.startswith(root+'AppIcon') and n.endswith('.png') for n in bundle.namelist())
            for key in ['NSCameraUsageDescription','NSMotionUsageDescription','NSLocationWhenInUseUsageDescription','NSBluetoothAlwaysUsageDescription']:
                assert info.get(key)
