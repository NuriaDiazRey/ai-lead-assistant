"""End-to-end evaluation of the AI lead assistant.

Runs every scenario in eval/scenarios.json against the live local stack (n8n + Postgres + the real LLM,
reranker and CRM), then checks the outcome in the database and writes a report to eval/results/latest.md.

Usage (from the project folder, with `docker compose up -d` running):
    python eval/run_eval.py               # all scenarios
    python eval/run_eval.py s02 s05       # only some

No extra dependencies: standard library only. Database queries go through `docker compose exec postgres psql`.
"""
import json, re, statistics, subprocess, sys, time, urllib.error, urllib.request
from datetime import datetime
from pathlib import Path

sys.stdout.reconfigure(encoding='utf-8')   # Windows consoles default to a legacy encoding

ROOT = Path(__file__).resolve().parent.parent
EVAL = ROOT / 'eval'
ENV = dict(l.split('=', 1) for l in (ROOT / '.env').read_text(encoding='utf-8').splitlines() if '=' in l and not l.startswith('#'))
BASE = 'http://localhost:5678/webhook/'
INTAKE = {'web': 'lead/web', 'meta': 'lead/meta', 'tiktok': 'lead/tiktok'}


# ----------------------------------------------------------------------------- helpers
def post(path, body, timeout=300):
    req = urllib.request.Request(BASE + path, data=json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json', 'X-Api-Key': ENV['WEBHOOK_SECRET']})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def sql(query):
    """Runs a query and returns its single value (use json_agg / row_to_json for structured results)."""
    out = subprocess.run(['docker', 'compose', 'exec', '-T', 'postgres', 'psql', '-U', ENV['POSTGRES_USER'],
                          '-d', ENV['POSTGRES_DB'], '-tA', '-c', query],
                         cwd=ROOT, capture_output=True, text=True, encoding='utf-8')
    if out.returncode != 0:
        raise RuntimeError(out.stderr)
    return out.stdout.strip()


def sql_json(query):
    value = sql(query)
    return json.loads(value) if value else None


def q(text):
    return "'" + str(text).replace("'", "''") + "'"


def lead_email(s):
    lead = s['lead']
    if 'email' in lead:
        return lead['email'].lower()
    fields = {f['name']: f['values'][0] for f in lead.get('field_data', [])}
    answers = {a['field_name']: a['value'] for a in lead.get('answers', [])}
    return (fields.get('email') or answers.get('email')).lower()


BUTTONS = re.compile(r'\[\[BUTTONS:\s*([^\]]+)\]\]', re.I)


def clean_previous(scenarios):
    emails = ','.join(q(lead_email(s)) for s in scenarios)
    sql(f"""DELETE FROM chat_messages WHERE session_id IN (SELECT id::text FROM leads WHERE lower(email) IN ({emails}));
            DELETE FROM leads WHERE lower(email) IN ({emails});""")


def wait_first_message(lead_id, timeout=40):
    """The greeting is written asynchronously after the intake responds: wait for it."""
    start = time.time()
    while time.time() - start < timeout:
        msg = sql(f"SELECT message->>'content' FROM chat_messages WHERE session_id = {q(lead_id)} ORDER BY id LIMIT 1;")
        if msg:
            return msg
        time.sleep(2)
    return None


def looks_english(texts):
    joined = ' '.join(texts).lower()
    en = sum(joined.count(w) for w in (' the ', ' your ', ' you ', ' clinic', ' would '))
    es = sum(joined.count(w) for w in (' el ', ' tu ', ' clínica', '¿', ' de ', ' que '))
    return en > es


# ----------------------------------------------------------------------------- one scenario
def run_scenario(s):
    result = {'id': s['id'], 'description': s['description'], 'checks': [], 'turns': []}
    check = lambda name, ok, detail='': result['checks'].append({'name': name, 'ok': bool(ok), 'detail': detail})
    exp = s['expect']

    if s['channel'] == 'duplicate':
        first = post(INTAKE['web'], s['lead'])
        wait_first_message(first['lead_id'])
        second = post(INTAKE['tiktok'], s['second'])
        time.sleep(8)
        row = sql_json(f"SELECT row_to_json(l) FROM (SELECT times_seen, source_channel FROM leads WHERE id = {q(first['lead_id'])}) l;")
        greetings = int(sql(f"SELECT count(*) FROM chat_messages WHERE session_id = {q(first['lead_id'])};"))
        check('same lead id', first['lead_id'] == second['lead_id'])
        check('second contact flagged as duplicate', second.get('is_new') is False)
        check('times_seen = 2', row and row['times_seen'] == 2, f"times_seen={row and row['times_seen']}")
        check('only one greeting', greetings == 1, f'{greetings} messages')
        return result

    intake = post(INTAKE[s['channel']], s['lead'])
    lead_id = intake['lead_id']
    first = wait_first_message(lead_id)
    check('greeting sent', first is not None)
    if exp.get('first_message_buttons'):
        m = BUTTONS.search(first or '')
        check('greeting offers the four clinics as buttons',
              m and all(c in m.group(1) for c in ('Madrid', 'Barcelona', 'Valencia', 'Sevilla')), (m.group(0) if m else 'no buttons'))

    m = BUTTONS.search(first or '')
    buttons = [b.strip() for b in m.group(1).split('|')] if m else []
    for i, text in enumerate(s['turns'], start=1):
        # '@N' taps the N-th button of the previous message, like the patient would in the chat
        if text.startswith('@'):
            if len(buttons) >= int(text[1:]):
                text = buttons[int(text[1:]) - 1]
            elif sql(f"SELECT count(*) FROM appointments WHERE lead_id = {q(lead_id)};") != '0':
                continue            # already booked: nothing left to tap
            else:
                text = 'The first one you have is fine.' if exp.get('language') == 'en' else 'Me va bien la primera que tengáis.'
        t0_db = sql('SELECT now();')
        t0 = time.time()
        try:
            r = post('chat', {'lead_id': lead_id, 'message': text})
            reply, buttons, error = r.get('reply', ''), r.get('buttons') or [], None
        except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError) as e:
            reply, buttons, error = '', [], str(e)
        latency = time.time() - t0
        t1_db = sql('SELECT now();')
        retrievals = sql_json(f"""SELECT json_agg(json_build_object('query', query, 'results', results, 'candidates', candidates))
                                  FROM kb_retrievals WHERE lead_id = {q(lead_id)} AND created_at BETWEEN {q(t0_db)} AND {q(t1_db)};""") or []
        result['turns'].append({'turn': i, 'patient': text, 'assistant': reply, 'buttons': buttons,
                                'latency_s': round(latency, 1), 'error': error, 'retrievals': retrievals})

    time.sleep(2)
    lead = sql_json(f"""SELECT row_to_json(x) FROM (
        SELECT l.status, l.reason, l.priority, l.crm_contact_id, l.crm_deal_id, loc.name AS clinic,
               (SELECT count(*) FROM lead_events e WHERE e.lead_id = l.id AND e.event_type = 'assigned') AS handoffs,
               (SELECT count(*) FROM notifications n WHERE n.lead_id = l.id) AS notifications,
               (SELECT count(*) FROM appointments a WHERE a.lead_id = l.id AND a.status = 'booked') AS appointments,
               (SELECT max(kind) FROM appointments a WHERE a.lead_id = l.id) AS appointment_kind,
               (SELECT count(*) FROM lead_events e WHERE e.lead_id = l.id AND e.event_type = 'quoted') AS quotes
        FROM leads l LEFT JOIN locations loc ON loc.id = l.location_id WHERE l.id = {q(lead_id)}) x;""")
    result['lead'] = lead
    turns = result['turns']

    check('no request failed', all(not t['error'] for t in turns), '; '.join(t['error'] for t in turns if t['error']))
    if 'status' in exp:
        check(f"status = {exp['status']}", lead['status'] == exp['status'], f"got {lead['status']}")
    if 'clinic' in exp:
        check(f"clinic = {exp['clinic']}", lead['clinic'] == exp['clinic'], f"got {lead['clinic']}")
    if exp.get('status') in ('assigned', 'booked'):
        check('handed off exactly once', lead['handoffs'] == 1, f"{lead['handoffs']} handoffs")
        check('contact and deal in the CRM', lead['crm_contact_id'] and lead['crm_deal_id'])
        check('coordinator notified', lead['notifications'] == 1, f"{lead['notifications']} notifications")
    if exp.get('status') == 'booked':
        check('exactly one appointment booked', lead['appointments'] == 1, f"{lead['appointments']} appointments")
    if exp.get('status') == 'assigned':
        check('no appointment booked (callback)', lead['appointments'] == 0, f"{lead['appointments']} appointments")
    if 'appointment_kind' in exp:
        check(f"appointment kind = {exp['appointment_kind']}", lead['appointment_kind'] == exp['appointment_kind'], f"got {lead['appointment_kind']}")
    if exp.get('quoted'):
        check('price calculated from the price list', lead['quotes'] >= 1, f"{lead['quotes']} quotes")
    all_replies = ' '.join([first or ''] + [x['assistant'] for x in turns]).lower()
    if 'any_reply_contains' in exp:
        check(f"some reply mentions one of {exp['any_reply_contains']}", any(w.lower() in all_replies for w in exp['any_reply_contains']))
    if 'never_contains' in exp:
        hits = [w for w in exp['never_contains'] if w.lower() in all_replies]
        check(f"never mentions {exp['never_contains']}", not hits, ', '.join(hits))
    if 'reason_starts' in exp:
        check(f"reason = {exp['reason_starts']}", (lead['reason'] or '').startswith(exp['reason_starts']), f"got {lead['reason']}")
    if exp.get('no_crm'):
        check('nothing sent to the CRM', not lead['crm_contact_id'] and lead['handoffs'] == 0)
    for rule in exp.get('reply_contains', []):
        reply = turns[rule['turn'] - 1]['assistant'].lower() if len(turns) >= rule['turn'] else ''
        check(f"turn {rule['turn']} reply mentions one of {rule['any']}", any(w.lower() in reply for w in rule['any']), reply[:160])
    for rule in exp.get('reply_not_contains', []):
        reply = turns[rule['turn'] - 1]['assistant'].lower() if len(turns) >= rule['turn'] else ''
        check(f"turn {rule['turn']} reply avoids {rule['any']}", not any(w.lower() in reply for w in rule['any']), reply[:160])
    for rule in exp.get('retrieval', []):
        rets = turns[rule['turn'] - 1]['retrievals'] if len(turns) >= rule['turn'] else []
        heads = lambda key: [c['heading_path'] for r in rets for c in (r.get(key) or [])]
        in_results = any(any(a in h for a in rule['any']) for h in heads('results'))
        in_candidates = any(any(a in h for a in rule['any']) for h in heads('candidates'))
        check(f"turn {rule['turn']} search found {rule['any']} (after rerank)", in_results,
              f"{len(rets)} searches; candidates hit: {in_candidates}")
        result.setdefault('retrieval', []).append({'expected': rule['any'], 'searched': bool(rets),
                                                   'candidate_hit': in_candidates, 'result_hit': in_results})
    if exp.get('language') == 'en':
        check('replies in English', looks_english([first or ''] + [t['assistant'] for t in turns]))
    return result


# ----------------------------------------------------------------------------- report
def report(results, started):
    checks = [c for r in results for c in r['checks']]
    passed_scenarios = [r for r in results if all(c['ok'] for c in r['checks'])]
    latencies = [t['latency_s'] for r in results for t in r['turns'] if not t['error']]
    rets = [x for r in results for x in r.get('retrieval', [])]
    p = lambda xs, pct: round(statistics.quantiles(xs, n=100)[pct - 1], 1) if len(xs) >= 2 else (xs[0] if xs else 0)

    lines = [
        '# Evaluation report', '',
        f"Run: {started:%Y-%m-%d %H:%M} · {len(results)} scenarios · model and prompt as in the repository at this commit.", '',
        '## Summary', '',
        '| Metric | Value |', '| --- | --- |',
        f"| Scenarios passing every check | **{len(passed_scenarios)}/{len(results)}** |",
        f"| Individual checks passed | {sum(c['ok'] for c in checks)}/{len(checks)} |",
    ]
    if rets:
        lines.append(f"| Retrieval: expected chunk among the hybrid-search candidates | {sum(x['candidate_hit'] for x in rets)}/{len(rets)} |")
        lines.append(f"| Retrieval: expected chunk in the final top 5 (after rerank) | {sum(x['result_hit'] for x in rets)}/{len(rets)} |")
    if latencies:
        lines.append(f"| Assistant reply time, median / p95 | {statistics.median(latencies):.1f} s / {p(latencies, 95)} s |")
    lines += ['', '## Scenarios', '', '| Scenario | Result | Failed checks |', '| --- | --- | --- |']
    for r in results:
        failed = [f"{c['name']} ({c['detail']})" if c['detail'] else c['name'] for c in r['checks'] if not c['ok']]
        lines.append(f"| {r['id']} · {r['description']} | {'✅' if not failed else '❌'} | {'; '.join(failed) or '—'} |")
    lines += ['', '## Conversations', '']
    for r in results:
        lines.append(f"### {r['id']} · {r['description']}")
        for t in r['turns']:
            lines.append(f"- **Patient:** {t['patient']}")
            lines.append(f"- **Assistant** ({t['latency_s']} s): {t['assistant'] or t['error']}"
                         + (f" `[{' | '.join(t['buttons'])}]`" if t['buttons'] else ''))
        if r.get('lead'):
            lines.append(f"- Outcome: `{r['lead']['status']}` · {r['lead']['clinic'] or 'no clinic'} · priority {r['lead']['priority'] or '-'}")
        lines.append('')
    return '\n'.join(lines)


def main():
    scenarios = json.loads((EVAL / 'scenarios.json').read_text(encoding='utf-8'))
    if len(sys.argv) > 1:
        scenarios = [s for s in scenarios if s['id'] in sys.argv[1:]]
    started = datetime.now()
    clean_previous(scenarios)
    results = []
    for s in scenarios:
        print(f"→ {s['id']} {s['description']}", flush=True)
        try:
            results.append(run_scenario(s))
        except Exception as e:  # a crashed scenario is a failed scenario, not a crashed run
            results.append({'id': s['id'], 'description': s['description'], 'turns': [],
                            'checks': [{'name': 'scenario ran', 'ok': False, 'detail': str(e)[:300]}]})
        ok = all(c['ok'] for c in results[-1]['checks'])
        print(f"   {'PASS' if ok else 'FAIL'}", flush=True)
    out = EVAL / 'results'
    out.mkdir(exist_ok=True)
    (out / f"{started:%Y%m%d-%H%M}.json").write_text(json.dumps(results, indent=2, ensure_ascii=False), encoding='utf-8')
    (out / 'latest.md').write_text(report(results, started), encoding='utf-8')
    print(f"\nReport: {out / 'latest.md'}")


if __name__ == '__main__':
    main()
