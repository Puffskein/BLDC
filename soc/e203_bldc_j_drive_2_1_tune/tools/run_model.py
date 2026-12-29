"""Offline regression of the delivered C controller against synthetic feedback."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
out = ROOT/'sim/build/model'
out.mkdir(exist_ok=True, parents=True)
with tempfile.TemporaryDirectory(prefix='j20m_',dir=os.getenv('BLDC_BUILD_ROOT')) as d:
    work = Path(d)
    for f in ['sim/test_motor.c', 'firmware/base/src/motor_control.c',
              'firmware/base/src/motor_control.h', 'firmware/base/src/adc_units.h']:
        shutil.copyfile(ROOT/f, work/Path(f).name)
    if os.name=='nt' and not os.getenv('CC'):
        finder = Path(os.environ['ProgramFiles(x86)'])/'Microsoft Visual Studio/Installer/vswhere.exe'
        vs = subprocess.check_output([finder,'-latest','-requires','Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
                                      '-property','installationPath','-utf8']).decode('utf-8-sig').strip()
        vc = Path(vs)/'VC/Auxiliary/Build/vcvars64.bat'
        if not vc.is_file():
            raise RuntimeError('Need MSVC or set CC to a native GCC/Clang executable')
        subprocess.run(f'cmd.exe /d /c call "{vc}" >nul && cl /nologo /std:c11 /W4 test_motor.c motor_control.c /Fe:model.exe',
                       cwd=work,check=True)
    else:
        subprocess.run([os.getenv('CC','cc'),'-std=c11','-Wall','-Wextra','test_motor.c',
                        'motor_control.c','-o','model.exe'],cwd=work,check=True)
    log = subprocess.check_output([str(work/'model.exe')],cwd=work,text=True)
    print(log)
    if 'PASS:' not in log:
        raise SystemExit('Missing model test pass marker')
    (out/'run.log').write_text(log,encoding='utf8')
    for path in work.glob('*.csv'):
        shutil.copyfile(path,out/path.name)
