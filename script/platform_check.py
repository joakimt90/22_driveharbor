import pathlib
import plistlib
import shutil
import subprocess
import uuid

root = pathlib.Path(__file__).resolve().parent.parent
name = 'HarborFixture-' + str(uuid.uuid4())
fixture = root / 'dist' / name
fixture.mkdir(parents=True)
image = fixture / 'fixture.dmg'
mount = fixture / name
mount.mkdir()
node = None
passed = False

def run(*args):
    return subprocess.run(args, check=True, capture_output=True).stdout

try:
    sdk = run('xcrun', '--sdk', 'macosx', '--show-sdk-path').decode().strip()
    fallback = pathlib.Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
    if fallback.is_dir():
        sdk = str(fallback)
    binary_dir = pathlib.Path(run('swift', 'build', '--package-path', str(root), '--build-system', 'native', '--show-bin-path').decode().strip())
    objects = sorted((binary_dir / 'HarborCore.build').glob('*.swift.o'))
    if not objects:
        raise RuntimeError('Build core first with script/test.sh')
    executable = fixture / 'PlatformCheck'
    sources = [root / 'script/PlatformCheck.swift', root / 'Sources/DriveHarbor/Models/Drive.swift', root / 'Sources/DriveHarbor/Services/DiskService.swift', root / 'Sources/DriveHarbor/Services/ReadOnlyProcess.swift']
    run('swiftc', '-sdk', sdk, '-parse-as-library', '-I', str(binary_dir / 'Modules'), '-o', str(executable), *map(str, sources), *map(str, objects))
    run('hdiutil', 'create', '-size', '64m', '-fs', 'HFS+', '-volname', name, str(image))
    attached = plistlib.loads(run('hdiutil', 'attach', '-plist', '-nobrowse', '-mountpoint', str(mount), str(image)))
    node = next(item['dev-entry'] for item in attached['system-entities'] if item.get('mount-point') == str(mount))
    result = subprocess.run([str(executable), str(mount), name], capture_output=True, text=True, timeout=100)
    print(result.stdout, end='')
    print(result.stderr, end='')
    if result.returncode:
        raise RuntimeError('Platform check failed: ' + str(result.returncode))
    passed = True
finally:
    if node:
        info = plistlib.loads(run('hdiutil', 'info', '-plist'))
        own_mounts = [entity.get('dev-entry') for entry in info.get('images', []) if entry.get('image-path') == str(image) for entity in entry.get('system-entities', [])]
        if node in own_mounts:
            subprocess.run(['hdiutil', 'detach', node], check=True)
    if passed:
        shutil.rmtree(fixture)
    else:
        print('INVALID/FAILED evidence retained at ' + str(fixture))
