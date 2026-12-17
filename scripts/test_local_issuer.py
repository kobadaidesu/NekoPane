"""Offline integration check restricted to a disposable Codex profile and a local test issuer."""
import base64
import http.client
import http.server
import json
import os
import signal
import subprocess
import sys
import tempfile
import threading
from pathlib import Path
from urllib.parse import parse_qs, urlsplit, urlencode
from probe_codex import Client, fixture, timeout

marker = 'nekopane-disposable-test-value'
host = '127.0.0.1'

def encode(obj):
    return base64.urlsafe_b64encode(json.dumps(obj).encode()).decode().rstrip('=')

class Stub(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, value):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('content-length', '0')))
        if self.path != '/oauth/token':
            return self.reply(404,{})
        form = parse_qs(body.decode())
        if form.get('code') != ['local-only'] or form.get('grant_type') != ['authorization_code']:
            return self.reply(400,{})
        claims = {'email': 'local-only@example.invalid',
                  'https://api.openai.com/auth': {'chatgpt_plan_type': 'enterprise',
                  'chatgpt_account_id': 'local-test-workspace'}}
        identity = '.'.join([encode({'alg':'none','typ':'JWT'}), encode(claims), encode('test-only')])
        self.reply(200,{'id_token':identity,'access_token':marker+'-access','refresh_token':marker+'-refresh'})

    def do_GET(self):
        if self.path.startswith("/backend-api/wham/accounts/check"):
            return self.reply(200,{"accounts":[{"id":"local-test-workspace", "workspace_backend_origin": "https://127.0.0.1:1", "account_routing_override": "NO_CONSTRAINT"}]})
        if self.path.startswith("/backend-api/wham/config/bundle"):
            return self.reply(200, {})
        self.reply(404, {})

def local_get(url):
    u=urlsplit(url)
    assert u.scheme == 'http' and u.hostname == host and u.port
    conn=http.client.HTTPConnection(host, u.port, timeout=12)
    conn.request('GET',u.path+('?' + u.query if u.query else ''))
    r=conn.getresponse()
    data=r.read()
    loc=r.getheader('location')
    conn.close()
    return r.status, loc, data

def test(root, url, store):
    home = root/'no-default-keychain'
    profile = root/'profile'
    tmp = root/'tmp'
    for d in (home,profile,tmp):
        d.mkdir(mode=0o700)
    cli=os.environ['NEKOPANE_TEST_CODEX']
    env={'HOME':str(home),'CODEX_HOME':str(profile),'TMPDIR':str(tmp),'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8',
         'CODEX_APP_SERVER_LOGIN_ISSUER':url,'NO_PROXY':host,
         'HTTPS_PROXY': 'http://127.0.0.1:1/', 'HTTP_PROXY':'http://127.0.0.1:1/'}
    if sys.platform == 'darwin':
        result = subprocess.run(['/usr/bin/security', 'default-keychain', '-d', 'user'],
                                env=env,cwd=home,capture_output=True)
        assert result.returncode != 0, "Expected an isolated home without a default Keychain"
        print('PASS default login keychain unavailable in isolated home')
    args=[cli,'app-server','--stdio','--strict-config','-c',f'cli_auth_credentials_store="{store}"',
          '-c','model_provider="openai"','-c','chatgpt_base_url="'+url+'/backend-api/"','-c','openai_base_url="'+url+'/v1"']
    client=Client(profile,False)
    def signed_in():
        return client.call('account/read',{'refreshToken':False})['account']
    def check_files():
        for path in root.rglob('*'):
            assert path.name != 'auth.json'
            if not path.is_symlink() and path.is_file():
                try: assert marker.encode() not in path.read_bytes(), path.name
                except FileNotFoundError: pass
    with fixture(profile) as requests:
        for num in range(2):
            signal.alarm(40)
            proc=client.process=subprocess.Popen(args, cwd=client.work,env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
            try:
                client.connect()
                cfg=client.call('config/read',{'includeLayers':False})['config']
                assert cfg['cli_auth_credentials_store']==store and cfg['chatgpt_base_url']==url+'/backend-api/' and cfg['openai_base_url']==url+'/v1'
                assert signed_in() is None
                if num==1:
                    print('PASS new process required fresh sign-in')
                    break
                reply=client.call('account/login/start',{'type':'chatgpt'})
                assert reply['type']=='chatgpt' and reply['authUrl'].startswith(url+'/')
                query=parse_qs(urlsplit(reply['authUrl']).query)
                callback=query['redirect_uri'][0]
                assert urlsplit(callback).path=='/auth/callback'
                status, next_url, body=local_get(callback+'?'+urlencode({'state':query['state'][0],'code':'local-only'}))
                if store == 'keyring':
                    assert b'persist_failed' in body
                    assert b'A default keychain could not be found' in body
                    print('PASS reproduced persist_failed and missing default keychain with Keychain storage')
                    break
                if status!=302:
                    print('Local callback response',status,'persist_failed?',b'persist_failed' in body)
                    raise AssertionError('local callback failed')
                assert urlsplit(callback).netloc==urlsplit(next_url).netloc
                status, _, _=local_get(next_url)
                assert status==200
                while True:
                    packet=client.events.popleft() if client.events else client.read()
                    if packet.get('method')=='account/login/completed':
                        assert packet['params']['loginId']==reply['loginId'] and packet['params']['success']
                        break
                account=signed_in()
                assert account and account['type']=='chatgpt' and account.get('planType')=='enterprise'
                print('PASS isolated mock browser callback, CLI notification and synthetic Enterprise account')
                check_files()
            finally:
                client.close()
                assert proc.returncode==0
                check_files()
                print('PASS no auth.json or test values in temporary directories')
                signal.alarm(0)
        assert not requests

if __name__ == '__main__':
    if not __debug__ or not (sys.platform == "darwin" and os.environ.get("GITHUB_ACTIONS") == "true"
                             and os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"):
        sys.exit("Run only on a disposable GitHub-hosted Mac")
    signal.signal(signal.SIGALRM, timeout)
    with http.server.ThreadingHTTPServer((host,0),Stub) as server:
        worker=threading.Thread(target=server.serve_forever,daemon=True)
        worker.start()
        try:
            for store in ('ephemeral', 'keyring'):
                with tempfile.TemporaryDirectory() as folder:
                    print('Testing',store)
                    test(Path(folder).resolve(), f'http://{host}:{server.server_port}', store)
        finally:
            server.shutdown()
            worker.join()
