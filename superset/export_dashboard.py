"""Read-only export of the existing user26 dashboard."""
from getpass import getpass
from pathlib import Path
from io import BytesIO
from zipfile import ZipFile
import requests
import yaml
from urllib.parse import urlsplit

BASE = 'http://127.0.0.1:18126'
s = requests.Session()
r = s.post(BASE+'/api/v1/security/login', json={'username':'team26','password':getpass('Superset password: '),'provider':'db','refresh':True}, timeout=30)
r.raise_for_status()
s.headers['Authorization'] = 'Bearer ' + r.json()['access_token']
r = s.get(BASE+'/api/v1/dashboard/user26', timeout=30)
r.raise_for_status()
dashboard = r.json()['result']
assert dashboard['dashboard_title'] == 'user26'
id_ = dashboard['id']
r = s.get(BASE+'/api/v1/dashboard/export/', params={'q':f'!({id_})'}, timeout=90)
r.raise_for_status()
with ZipFile(BytesIO(r.content)) as z:
    assert z.testzip() is None
    paths = z.namelist()
    charts = [p for p in paths if '/charts/' in p and p.endswith(('.yaml','.yml'))]
    if len(charts) != 8:
        raise RuntimeError(f'Expected 8 exported charts, got {len(charts)}')
    # The current connection uses .pgpass. Do not publish a bundle with a password.
    for p in paths:
        if '/databases/' in p and p.endswith(('.yaml','.yml')):
            data = yaml.safe_load(z.read(p))
            uri = data.get('sqlalchemy_uri') or ''
            if urlsplit(uri).password not in (None,'','XXXXXXXXXX','**********') or data.get('password'):
                raise RuntimeError('Database export contains a password; review locally before sharing.')
    print('Exported chart files:', len(charts))
Path('dashboard_export.zip').write_bytes(r.content)
print('Saved dashboard_export.zip, dashboard ID:', id_)
