"""Refresh only the backup Codex catalog from Magpie's local, registered routes."""
import hashlib
import json
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import tomllib
from urllib import request
from urllib.parse import urlsplit

from MagpieAppServer import is_desktop_route, is_official_chatgpt_route


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def refresh():
    product = Path(os.environ.get('DREAMSKIN_PRODUCT_ROOT') or Path(__file__).resolve().parents[2])
    settings = Path(os.environ.get('CODEX_HOME') or (Path.home() / '.codex-magpie-live'))
    if not (settings / 'config.toml').is_file():
        settings = Path.home() / '.codex-magpie-backup'
    cfg = tomllib.loads((settings / 'config.toml').read_text('utf-8-sig'))
    provider = cfg['model_providers']['magpie']
    endpoint = urlsplit(provider['base_url'])
    if (endpoint.scheme, endpoint.hostname, endpoint.path.rstrip('/')) != ('http', '127.0.0.1', '/v1'):
        raise ValueError('Expected the local Magpie /v1 gateway.')
    if endpoint.username or endpoint.password or endpoint.query or endpoint.fragment:
        raise ValueError('Invalid local gateway URL.')
    origin = f'http://{endpoint.netloc}'
    headers = dict(provider.get('http_headers', {}))
    headers['Authorization'] = 'Bearer ' + provider['experimental_bearer_token']
    opener = request.build_opener(request.ProxyHandler({}), NoRedirect())
    with opener.open(request.Request(origin + '/v1/models', headers=headers), timeout=5) as response:
        raw = response.read(2_000_001)
    if len(raw) > 2_000_000:
        raise ValueError('Magpie catalog is too large.')
    routes = json.loads(raw)
    ids = [item['id'] for item in routes['data']]
    if routes.get('has_more') or len(set(ids)) != len(ids):
        raise ValueError('Incomplete Magpie model list.')
    ids = [route for route in ids if is_desktop_route(route)]
    # The gateway reports the upstream owner. Routes owned by the signed-in
    # ChatGPT/Codex account are dropped: the backup desktop must not spend the
    # official allowance that the official desktop still needs.
    official = {item['id'] for item in routes['data'] if item.get('owned_by') == 'codex'}
    ids = [route for route in ids if route not in official]
    # Keep MuseWork out of the backup desktop catalog.
    banned = {item['id'] for item in routes['data'] if item.get('owned_by') == 'musework'}
    ids = [route for route in ids if route not in banned]
    if cfg['model'] not in ids:
        raise ValueError('The backup default is unavailable in the filtered model list.')

    # The CLI exports a remote installation bundle. Only its model catalog is used.
    # The dummy key labels the *generated* config, which is discarded in memory.
    executable = os.environ.get('DREAMSKIN_MAGPIE_CLI') or shutil.which('magpie.com') or shutil.which('magpie.exe')
    if not executable or not Path(executable).is_file():
        raise FileNotFoundError('Set DREAMSKIN_MAGPIE_CLI to the installed Magpie executable.')
    exported = subprocess.run(
        [executable, 'agent', 'config', 'codex', '--gateway', origin,
         '--key', 'catalog-export-placeholder', '--model', cfg['model'], '--models', ','.join(ids), '--json'],
        capture_output=True, timeout=20, check=True, creationflags=subprocess.CREATE_NO_WINDOW,
    )
    files = json.loads(exported.stdout)['files']
    catalog = json.loads(next(f['content'] for f in files if f['path'] == '.codex/magpie-models.json'))
    models = {m['slug']: m for m in catalog['models']}
    catalog['models'] = [models[route] for route in ids]
    if any(m['visibility'] != 'list' for m in catalog['models']):
        raise ValueError('Magpie exported a hidden route.')
    # Fail closed if an official-account route reached the catalog anyway.
    leftover = [m['slug'] for m in catalog['models']
                if is_official_chatgpt_route(m['slug'], m.get('display_name'))]
    if leftover:
        raise ValueError('The catalog still contains official account routes.')
    target = settings / 'models.json'
    if (settings / cfg['model_catalog_json']).resolve() != target.resolve():
        raise ValueError('Unexpected backup catalog destination.')
    old = target.read_bytes() if target.exists() else None
    if old and json.loads(old) == catalog:
        return len(ids)
    if old:
        backup = product / 'work' / 'parallel-desktops' / 'catalog-history'
        backup.mkdir(parents=True, exist_ok=True)
        previous = backup / (hashlib.sha256(old).hexdigest() + '.json')
        if not previous.exists():
            previous.write_bytes(old)
        if previous.read_bytes() != old:
            raise OSError('Catalog rollback copy does not match.')
    with tempfile.NamedTemporaryFile(dir=settings, suffix='.tmp', delete=False) as tmp:
        temp = Path(tmp.name)
    try:
        temp.write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        os.replace(temp, target)
    finally:
        temp.unlink(missing_ok=True)
    return len(ids)


if __name__ == '__main__':
    print(f'Magpie catalog: {refresh()} selectable routes')
