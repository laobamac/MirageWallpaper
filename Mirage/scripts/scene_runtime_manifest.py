__copyright__ = "Copyright © 2026 王孝慈. All rights reserved."

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess


BACKENDS = ['vulkan', 'metal']
LIBRARIES = ('libMirageSceneSaver.dylib', 'libMirageSceneMetal.dylib', 'libMoltenVK.dylib')


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            result.update(block)
    return result.hexdigest()


def record(app, verify=False):
    contents = app.resolve() / 'Contents'
    shared = contents / 'Extensions/MirageWallpaperExtension.appex/Contents'
    paths = list((shared / 'Frameworks').glob('*.dylib'))
    paths += list((shared / 'Resources/assets').rglob('*'))
    if not (shared / 'Resources/assets').is_dir() or not any(p.is_file() for p in (shared / 'Resources/assets').rglob('*')):
        raise ValueError('Scene assets are missing')
    for path in paths:
        if not path.resolve().is_relative_to(shared) or not path.exists():
            raise ValueError(f'Unresolved runtime resource or path outside the extension: {path}')
    files = {str(path.relative_to(contents)): digest(path) for path in sorted(paths)
             if path.is_file() and not path.is_symlink()}
    if not all((shared / 'Frameworks' / name).is_file() for name in (*LIBRARIES, 'libMirageWebSaver.dylib')):
        raise ValueError('Shared scene runtime is incomplete')
    manifest = dict(abi=2, backend=BACKENDS[0], backends=BACKENDS, files=files,
                    links={str(p.relative_to(contents)): str(p.readlink()) for p in sorted(paths) if p.is_symlink()})
    data = (json.dumps(manifest, sort_keys=True, separators=(',', ':')) + '\n').encode()
    fingerprint = hashlib.sha256(data).hexdigest()
    target = shared / 'Resources/scene-runtime.json'
    if target.is_symlink() or not target.resolve().is_relative_to(contents):
        raise ValueError('Scene manifest must reside in the extension')
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    components = [contents] + list((contents / 'Extensions').glob('*.appex/Contents')) + list((contents / 'Resources/Screen Savers').glob('*.saver/Contents'))
    if verify:
        if target.read_bytes() != data:
            raise ValueError('Shared runtime changed after packaging')
        for component in components:
            metadata = plistlib.loads((component / 'Info.plist').read_bytes())
            if (metadata.get('MirageSceneRuntimeFingerprint') != fingerprint
                    or metadata.get('MirageSceneRuntimeABI') != 2 or metadata.get('MirageWebRuntimeABI') != 1
                    or metadata.get('MirageSceneBackend') != BACKENDS[0]
                    or metadata.get('MirageSceneBackends') != BACKENDS):
                raise ValueError(f'Runtime identity mismatch: {component}')
    else:
        target.write_bytes(data)
        for component in components:
            path = component / 'Info.plist'
            metadata = plistlib.loads(path.read_bytes())
            metadata.update(MirageSceneRuntimeFingerprint=fingerprint, MirageSceneRuntimeABI=2, MirageWebRuntimeABI=1,
                            MirageSceneBackend=BACKENDS[0], MirageSceneBackends=BACKENDS,
                            MirageHostBundleIdentifier=info['CFBundleIdentifier'])
            path.write_bytes(plistlib.dumps(metadata))
    print(f'Shared runtime verified: {len(files)} files, Vulkan + Metal ABI 2')


def audit(app):
    contents = app.resolve() / 'Contents'
    shared = contents / 'Extensions/MirageWallpaperExtension.appex/Contents'
    renderers = contents / 'Resources/Renderers'
    frameworks = shared / 'Frameworks'
    vulkan, metal, driver = (frameworks / name for name in LIBRARIES)
    for path in contents.rglob('*'):
        if path.name.lower() in ('vulkan', 'moltenvk_icd.json') or path.name.lower().startswith('libvulkan'):
            raise ValueError(f'Unexpected Vulkan loader or ICD: {path}')
        if path.name.lower().startswith('libmoltenvk') and path.resolve() != driver:
            raise ValueError(f'Unexpected MoltenVK runtime: {path}')
    for name in (*('Frameworks/' + lib for lib in LIBRARIES), 'Resources/assets', 'Resources/scene-runtime.json'):
        if (contents / name).resolve(strict=True) != (shared / name).resolve(strict=True):
            raise ValueError(f'Shared runtime is duplicated: {name}')
    diagnostics = contents / 'Resources/SceneDiagnostics'
    if diagnostics.exists():
        manifest = json.loads((diagnostics / 'manifest.json').read_text())
        if manifest.get('backends') != BACKENDS or manifest.get('schema') != 3:
            raise ValueError('Incompatible diagnostic payload')

    def output(*args):
        return subprocess.check_output(args, text=True, errors='replace')

    launchers = {renderers / (tool + suffix): library
                 for tool in ('SceneWallpaper', 'SceneBaker')
                 for suffix, library in (('', vulkan), ('Metal', metal))}
    binaries = list(launchers)
    binaries.extend(p for p in frameworks.glob('*.dylib') if not p.is_symlink())
    binaries.extend(p for p in (shared / 'MacOS').glob('*') if p.is_file())
    for binary in binaries:
        linked = output('otool', '-L', binary)
        commands = output('otool', '-l', binary)
        symbols = output('nm', '-guj', binary)
        if (re.search(r'\b(?:libvulkan|libglfw)', linked, re.I) or
                re.search(r'^\s*(?:name|path) /(?:Users/|opt/homebrew/|usr/local/|private/tmp/|tmp/)', commands, re.M)):
            raise ValueError(f'Unexpected graphics dependency or developer path: {binary}')
        if binary in launchers:
            dependencies = {lib for lib in (metal, vulkan) if '@rpath/' + lib.name + ' ' in linked}
            if dependencies != {launchers[binary]}:
                raise ValueError(f'Scene launcher linked to incorrect runtime: {binary}')
        payload = binary.read_bytes()
        if binary.parent == shared / 'MacOS':
            payload = payload.replace(b'Contents/Frameworks/libMoltenVK.dylib', b'')
        if binary == vulkan:
            if '@loader_path/libMoltenVK.dylib ' not in linked or '_vkGetInstanceProcAddr' not in symbols:
                raise ValueError('Vulkan runtime is missing its direct MoltenVK dependency')
        elif binary != driver and ('libMoltenVK' in linked or re.search(r'^_vk[A-Z]', symbols, re.M)
                or re.search(rb'lib(?:vulkan|MoltenVK)[^/ \0]*\.dylib|vkGetInstanceProcAddr|VK_ICD_FILENAMES|VK_DRIVER_FILES', payload)):
            raise ValueError(f'Unexpected Vulkan dependency: {binary}')
        if binary == metal and ('Metal.framework/' not in linked or vulkan.name in linked):
            raise ValueError('Native Metal runtime dependency mismatch')
    required = {'_MirageSceneWallpaperMain', '_MirageSceneBakerMain', '_MirageSceneDesktopSetFirstFrameCallback'}
    required.update('_MirageScene' + host + call for host in ('Desktop', 'Saver')
                    for call in ('Create', 'CreateWithPosition', 'CreateWithRuntime', 'Destroy', 'SetPaused'))
    for library in (vulkan, metal):
        symbols = set(output('nm', '-gjU', library).splitlines())
        if symbols != required:
            raise ValueError(f'Scene export mismatch in {library}: {sorted(required ^ symbols)}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('app', type=Path)
    parser.add_argument('--verify', action='store_true')
    args = parser.parse_args()
    record(args.app, args.verify)
    if args.verify:
        audit(args.app)
