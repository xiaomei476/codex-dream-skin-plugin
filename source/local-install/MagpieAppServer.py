"""Launch the desktop app-server with shared local history and Magpie-only routing."""
import http.client
import http.server
import secrets
import threading
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tomllib
from urllib.parse import urlsplit
import zipfile


def is_desktop_route(model):
    return isinstance(model, str) and not model.startswith(('auto/', 'group/'))


# Routes whose upstream is the signed-in ChatGPT/Codex account. The backup
# desktop must never offer them: they burn the official quota that the
# official desktop still needs, and the account usage gate blocks every other
# route in that window once the allowance is gone.
OFFICIAL_CHATGPT_ROUTE_PREFIX = 'codex/'
OFFICIAL_CHATGPT_LABEL_SUFFIX = '· ChatGPT'


def is_official_chatgpt_route(model, display_name=None):
    if not isinstance(model, str):
        return False
    if model.startswith(OFFICIAL_CHATGPT_ROUTE_PREFIX):
        return True
    if isinstance(display_name, str) and display_name.rstrip().endswith(OFFICIAL_CHATGPT_LABEL_SUFFIX):
        return True
    return False


def build(destination):
    from pip._vendor.distlib.scripts import WRAPPERS
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, 'w') as bundle:
        bundle.write(__file__, '__main__.py')
    destination = Path(destination)
    temp = destination.with_suffix('.pending')
    temp.write_bytes(WRAPPERS['t64.exe'] + f'#!"{sys.executable}"\n'.encode() + archive.getvalue())
    temp.replace(destination)


def main():
    if sys.argv[1:2] == ['--build'] and __file__.endswith('.py') and Path(__file__).is_file():
        build(sys.argv[2])
        return 0
    cli = Path(os.environ['DREAMSKIN_OFFICIAL_CLI'])
    args = sys.argv[1:]
    env = os.environ.copy()
    env['CODEX_APP_RUNTIME_CLI_PATH'] = str(cli)
    env.pop('CODEX_CLI_PATH', None)
    if 'app-server' in args:
        # Read the live home, not the retired backup: the desktop's own settings
        # (approval mode, sandbox, model) must be the ones this process honours.
        settings = Path(env.get('CODEX_HOME') or (Path.home() / '.codex-magpie-live'))
        if not (settings / 'config.toml').is_file():
            settings = Path.home() / '.codex-magpie-backup'
        cfg = tomllib.loads((settings / 'config.toml').read_text('utf-8-sig'))
        provider = cfg['model_providers']['magpie']
        url = urlsplit(provider['base_url'])
        if url.scheme != 'http' or url.hostname != '127.0.0.1' or url.username or url.password:
            raise ValueError('Expected a local Magpie gateway')
        # Codex locks the provider ID on first write. Keep it and replace only
        # this process's inference URL. Rebuild upstream headers from scratch.
        catalog = (settings / cfg['model_catalog_json']).resolve()
        models = {
            model['slug']
            for model in json.loads(catalog.read_text('utf-8-sig'))['models']
            if is_desktop_route(model['slug'])
            and not is_official_chatgpt_route(model['slug'], model.get('display_name'))
        }
        default_model = cfg['model']
        if default_model not in models:
            raise ValueError('The backup default must be a selectable direct model')
        prefix = '/' + secrets.token_urlsafe(32)
        class Relay(http.server.BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                self.send_error(426 if self.headers.get("Upgrade", "").lower() == "websocket" else 404)

            def do_POST(self):
                suffix = self.path.removeprefix(prefix)
                if suffix not in ('/responses', '/responses/compact') or not self.path.startswith(prefix + '/'):
                    self.send_error(404)
                    return
                if self.headers.get('Content-Encoding', 'identity') != 'identity':
                    self.send_error(415)
                    return
                conn = http.client.HTTPConnection(url.hostname, url.port, timeout=300)
                started = False
                try:
                    payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                    if payload.get('model') not in models:
                        payload['model'] = default_model
                    headers = dict(provider.get('http_headers', {}))
                    headers.update({'Authorization': 'Bearer ' + provider['experimental_bearer_token'],
                                    'Content-Type': 'application/json', 'Accept': 'text/event-stream, application/json'})
                    conn.request('POST', url.path.rstrip('/') + suffix, json.dumps(payload).encode(), headers)
                    response = conn.getresponse()
                    self.send_response(response.status)
                    self.send_header('Content-Type',response.getheader('Content-Type','application/json'))
                    self.end_headers()
                    started = True
                    while chunk := response.read1(65536):
                        self.wfile.write(chunk)
                        self.wfile.flush()
                except (ValueError, TypeError, OSError, http.client.HTTPException):
                    if not started:
                        self.send_error(502)
                finally:
                    conn.close()

        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Relay)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        overrides = {'model_provider':'openai', 'openai_base_url':f'http://127.0.0.1:{server.server_port}{prefix}',
                     'model':default_model, 'model_catalog_json':str(catalog),
                     'features.enable_request_compression':False,
                     'sandbox_mode':cfg['sandbox_mode'], 'approval_policy':cfg['approval_policy']}
        # This desktop is the same app on the same machine: keep the app, plugin
        # and MCP surface of the official desktop. Set the legacy switch only for
        # diagnosing a model that cannot cope with the full tool schema.
        if os.environ.get('DREAMSKIN_MAGPIE_MINIMAL_SURFACE') == '1':
            overrides['features.apps'] = False
            overrides['features.plugins'] = False
            primary = tomllib.loads((Path(env['CODEX_HOME']) / 'config.toml').read_text('utf-8-sig'))
            for server_name in primary.get('mcp_servers', {}):
                overrides['mcp_servers.' + server_name + '.enabled'] = False
        for key, value in overrides.items():
            args.extend(['-c', key + '=' + json.dumps(value, ensure_ascii=False)])
    return subprocess.call([str(cli), *args], env=env)


if __name__ == '__main__':
    sys.exit(main())
