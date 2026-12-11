#!/usr/bin/env python3
"""Prepare pinned TUN binaries and source-versioned built-in rule snapshots."""
import argparse, base64, hashlib, ipaddress, json, os, pathlib, shutil, subprocess, tarfile, tempfile, urllib.request
ROOT = pathlib.Path(__file__).resolve().parents[1]
RULES = ROOT / 'ShadowsocksX-NG/rules'
VERSION = '1.14.9'
REPO = 'Loyalsoldier/clash-rules'

def api(path):
    if shutil.which('gh'):
        return json.loads(subprocess.check_output(['gh', 'api', path]))
    request = urllib.request.Request('https://api.github.com/' + path, headers={'User-Agent': 'ShadowsocksX-NG-build'})
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)

def blob(repo, path, revision):
    info = api(f'repos/{repo}/contents/{path}?ref={revision}')
    if info.get('encoding') != 'base64':
        info = api(f'repos/{repo}/git/blobs/{info["sha"]}')
    return base64.b64decode(info['content'])

def rules():
    RULES.mkdir(parents=True, exist_ok=True)
    manifest = {}
    for key, path in [('mainland-domains', 'direct.txt'), ('mainland-ip', 'cncidr.txt')]:
        revision = api(f'repos/{REPO}/commits?sha=release&path={path}&per_page=1')[0]
        data = blob(REPO, path, revision['sha'])
        values = []
        for line in data.decode('utf-8').splitlines():
            line = line.strip()
            if not line or line.startswith('#') or line == 'payload:':
                continue
            assert line.startswith('- '), 'Unexpected rule format'
            value = line[2:].strip().strip("'\"")
            if key == 'mainland-domains':
                value = value.removeprefix('+.').removeprefix('.')
                assert value and all(c.isascii() and (c.isalnum() or c in '.-_') for c in value), value
            else:
                network = ipaddress.ip_network(value, strict=False)
                assert network.prefixlen > 0
            values.append(value)
        assert len(values) > 100, 'Rule snapshot too small'
        if key == 'mainland-ip':
            assert any(':' in v for v in values), 'IPv6 rules missing'
        normalized = ('\n'.join(sorted(set(values))) + '\n').encode()
        filename = key + '.txt'
        (RULES / filename).write_bytes(normalized)
        manifest[key] = {'file': filename, 'source': REPO, 'sourcePath': path,
                         'revision': revision['sha'], 'sourceDate': revision['commit']['committer']['date'],
                         'sha256': hashlib.sha256(normalized).hexdigest()}
        print(f'{key}: {len(values)} rules, source {revision["sha"][:12]}')
    (RULES / 'manifest.json').write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n')
    (ROOT / 'ShadowsocksX-NG/gfwlist.txt').write_bytes(blob('gfwlist/gfwlist', 'gfwlist.txt', 'master'))
    (RULES / 'SOURCE-LICENSE.txt').write_bytes(blob(REPO, 'LICENSE', 'master'))

def core():
    target = ROOT / "ShadowsocksX-NG/sing-box"
    if target.exists():
        version = subprocess.check_output([str(target), "version"], text=True)
        if "version " + VERSION in version: return
    release = api(f'repos/SagerNet/sing-box/releases/tags/v{VERSION}')
    assets = {a['name']: a for a in release['assets']}
    binaries = []
    with tempfile.TemporaryDirectory(prefix='ss-ng-core-') as directory:
        tmp = pathlib.Path(directory)
        for arch in ['amd64', 'arm64']:
            asset = assets[f'sing-box-{VERSION}-darwin-{arch}.tar.gz']
            archive = tmp / (arch + '.tar.gz')
            subprocess.run(['curl', '--fail', '--location', '--retry', '3', '--silent', '--show-error',
                            asset['browser_download_url'], '--output', str(archive)], check=True)
            expected = asset.get('digest', '')
            if not expected.startswith('sha256:'):
                raise RuntimeError('Upstream release has no SHA-256 digest')
            assert hashlib.sha256(archive.read_bytes()).hexdigest() == expected[7:], 'Core digest mismatch'
            with tarfile.open(archive) as tar:
                member = next(m for m in tar.getmembers() if m.isfile() and m.name.endswith('/sing-box'))
                binary = tmp / ('sing-box-' + arch)
                binary.write_bytes(tar.extractfile(member).read())
                binary.chmod(0o755)
                binaries.append(str(binary))
        target = ROOT / 'ShadowsocksX-NG/sing-box'
        subprocess.run(['lipo', '-create', *binaries, '-output', str(target)], check=True)
        target.chmod(0o755)
    (RULES / 'SING-BOX-LICENSE.txt').write_bytes(blob('SagerNet/sing-box', 'LICENSE', 'v' + VERSION))
    print('Prepared sing-box ' + VERSION)

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--rules', action='store_true')
    parser.add_argument('--core', action='store_true')
    args = parser.parse_args()
    if args.rules: rules()
    if args.core: core()
