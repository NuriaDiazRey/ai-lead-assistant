"""One-command setup for a fresh n8n: credentials, workflows, activation and knowledge ingestion.

Before running it:
  1. cp .env.example .env and fill in every value (database, webhook secret, OpenAI, Cohere, HubSpot).
  2. docker compose up -d, open http://localhost:5678, create your n8n owner account.
  3. In n8n: Settings > n8n API > Create an API key, and paste it into .env as N8N_API_KEY.

Then, from the project folder:
    python scripts/setup.py

It is safe to run again: existing credentials and workflows (matched by name) are updated, not duplicated.
Standard library only.
"""
import json, sys, time, urllib.error, urllib.request
from pathlib import Path

sys.stdout.reconfigure(encoding='utf-8')
ROOT = Path(__file__).resolve().parent.parent
ENV = dict(l.split('=', 1) for l in (ROOT / '.env').read_text(encoding='utf-8').splitlines() if '=' in l and not l.startswith('#'))
N8N = ENV.get('N8N_URL', 'http://localhost:5678').rstrip('/')
REQUIRED = ['N8N_API_KEY', 'POSTGRES_USER', 'POSTGRES_PASSWORD', 'POSTGRES_DB', 'WEBHOOK_SECRET',
            'OPENAI_API_KEY', 'COHERE_API_KEY', 'HUBSPOT_ACCESS_TOKEN']
missing = [k for k in REQUIRED if not ENV.get(k)]
if missing:
    sys.exit(f"Missing values in .env: {', '.join(missing)}")


def call(method, path, body=None):
    req = urllib.request.Request(f'{N8N}/api/v1{path}', method=method,
                                 headers={'X-N8N-API-KEY': ENV['N8N_API_KEY'], 'Content-Type': 'application/json', 'Accept': 'application/json'},
                                 data=json.dumps(body).encode() if body is not None else None)
    try:
        with urllib.request.urlopen(req) as r:
            return json.loads(r.read() or b'{}')
    except urllib.error.HTTPError as e:
        sys.exit(f'n8n API error on {method} {path}: {e.code} {e.read().decode()[:400]}')


# ----------------------------------------------------------------------------- 1. credentials
# Names must match the ones referenced inside the exported workflows.
CREDENTIALS = [
    ('Lead router DB', 'postgres', {'host': 'postgres', 'port': 5432, 'database': ENV['POSTGRES_DB'], 'user': ENV['POSTGRES_USER'],
                                    'password': ENV['POSTGRES_PASSWORD'], 'ssl': 'disable', 'sshTunnel': False, 'allowUnauthorizedCerts': False}),
    ('OpenAI account', 'openAiApi', {'apiKey': ENV['OPENAI_API_KEY']}),
    ('Cohere account', 'cohereApi', {'apiKey': ENV['COHERE_API_KEY']}),
    ('HubSpot Service Key account', 'hubspotAppToken', {'appToken': ENV['HUBSPOT_ACCESS_TOKEN']}),
    ('Webhook API key', 'httpHeaderAuth', {'name': 'X-Api-Key', 'value': ENV['WEBHOOK_SECRET']}),
]
existing = {c['name']: c for c in call('GET', '/credentials').get('data', [])}
cred_by_type = {}
for name, ctype, data in CREDENTIALS:
    if name in existing:
        cred = existing[name]
        print(f'credential exists: {name}')
    else:
        cred = call('POST', '/credentials', {'name': name, 'type': ctype, 'data': data})
        print(f'credential created: {name}')
    cred_by_type[ctype] = {'id': cred['id'], 'name': name}

# ----------------------------------------------------------------------------- 2. workflows
manifest = json.loads((ROOT / 'workflows' / 'manifest.json').read_text(encoding='utf-8'))
current = {w['name']: w for w in call('GET', '/workflows?limit=250').get('data', [])}
new_ids = {}            # exported id -> id in this n8n
# Create every workflow first (empty shell) so cross-references can be remapped.
for item in manifest:
    wf = json.loads((ROOT / 'workflows' / item['file']).read_text(encoding='utf-8'))
    if wf['name'] in current:
        new_ids[item['id']] = current[wf['name']]['id']
    else:
        shell = call('POST', '/workflows', {'name': wf['name'], 'nodes': [], 'connections': {}, 'settings': {'executionOrder': 'v1'}})
        new_ids[item['id']] = shell['id']


def remap(obj):
    """Points credentials and sub-workflow references at the ids of this n8n."""
    if isinstance(obj, dict):
        if obj.get('__rl') and obj.get('value') in new_ids:
            obj['value'] = new_ids[obj['value']]
            obj.pop('cachedResultUrl', None)
        for k, v in obj.items():
            remap(v)
    elif isinstance(obj, list):
        for v in obj:
            remap(v)


for item in manifest:                      # manifest order = dependency order (sub-workflows first)
    wid = new_ids[item['id']]
    wf = json.loads((ROOT / 'workflows' / item['file']).read_text(encoding='utf-8'))
    for n in wf['nodes']:
        for ctype in list((n.get('credentials') or {}).keys()):
            n['credentials'][ctype] = cred_by_type[ctype]
        remap(n['parameters'])
    settings = wf.get('settings') or {}
    if settings.get('errorWorkflow') in new_ids:
        settings['errorWorkflow'] = new_ids[settings['errorWorkflow']]
    if call('GET', f'/workflows/{wid}').get('active'):
        call('POST', f'/workflows/{wid}/deactivate')
    call('PUT', f'/workflows/{wid}', {'name': wf['name'], 'nodes': wf['nodes'], 'connections': wf['connections'], 'settings': settings})
    if item.get('activate', True):
        call('POST', f'/workflows/{wid}/activate')
    print(f"workflow ready: {wf['name']}")

# ----------------------------------------------------------------------------- 3. knowledge base
req = urllib.request.Request(f'{N8N}/webhook/knowledge/ingest', method='POST', data=b'{}',
                             headers={'Content-Type': 'application/json', 'X-Api-Key': ENV['WEBHOOK_SECRET']})
urllib.request.urlopen(req).read()
print('knowledge ingestion started (it takes a few seconds)')
time.sleep(15)

print(f"""
Done. Next steps:
  • Send sample leads:     .\\scripts\\send-sample.ps1        (PowerShell)
  • Chat with the assistant: open demo/index.html in your browser, set the n8n URL and your WEBHOOK_SECRET
  • Run the evaluation:    python eval/run_eval.py
""")
