import json, os, re, subprocess, sys, time, random, urllib.request, urllib.error
REF = os.environ['REF']; TOK = os.environ['SUPABASE_ACCESS_TOKEN']
USER = '84560942-007c-4291-8f8a-a64466adb345'
MODO = open('.github/natal/pedido.txt').read().split()[0]
OUT = '/tmp/o'; os.makedirs(OUT, exist_ok=True)

def http(url, body=None, headers=None, method=None):
    h = {'Content-Type': 'application/json', 'User-Agent': 'fox-natal'}; h.update(headers or {})
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None, headers=h, method=method or ('POST' if body is not None else 'GET'))
    try:
        with urllib.request.urlopen(req, timeout=120) as r: return r.status, r.read().decode()
    except urllib.error.HTTPError as e: return e.code, e.read().decode()
    except Exception as e: return 0, str(type(e).__name__)

def sql(q):
    c, t = http(f'https://api.supabase.com/v1/projects/{REF}/database/query', {'query': q}, {'Authorization': 'Bearer ' + TOK})
    if c >= 300: raise SystemExit('sql http %s' % c)
    return json.loads(t)

def salvar(obj):
    open(OUT + '/progresso.json', 'w').write(json.dumps(obj))
    cmds = ['rm -rf .git', 'git init -q -b resultado', 'git config user.email a@b.c', 'git config user.name robo', 'git add .', 'git commit -qm p',
            'git push -qf "https://x-access-token:%s@github.com/%s.git" resultado' % (os.environ['GH'], os.environ['REPO'])]
    for c in cmds: subprocess.run(c, shell=True, cwd=OUT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

sql('''create table if not exists public.fox_natal_envios(client_id text primary key, numero text not null, grupo text not null, estado text not null default 'enviando', http int, criado timestamptz not null default now());
alter table public.fox_natal_envios enable row level security;''')
hoje = sql("select to_char((now() at time zone 'America/Sao_Paulo')::date,'YYYY-MM-DD') d")[0]['d']
conta = sql(f"select instance_name, test_number from public.fox_whatsapp_accounts where user_id='{USER}'")[0]
inst = conta['instance_name']

c, t = http(f'https://api.supabase.com/v1/projects/{REF}/api-keys?reveal=true', headers={'Authorization': 'Bearer ' + TOK})
keys = [k['api_key'] for k in json.loads(t) if k.get('api_key')]
for k in keys: print('::add-mask::' + k)
URL = f'https://{REF}.supabase.co/functions/v1/fox-natal'
KEY = None
DIAG = []
for k in keys:
    c, r = http(URL, {'acao': 'contagem', 'instance': inst}, {'Authorization': 'Bearer ' + k})
    DIAG.append(str(c) + ' ' + r[:120])
    if 'conectado' in r: KEY = k; conectado = '"conectado":true' in r.replace(' ', ''); break
if not KEY: salvar({'erro': 'sem_chave', 'respostas': DIAG, 'instancia_ok': bool(inst)}); raise SystemExit('sem chave')
if not conectado: salvar({'erro': 'whatsapp_desconectado'}); raise SystemExit('desconectado')

def norm(z):
    d = re.sub(r'\D', '', z or '')
    if len(d) in (10, 11): d = '55' + d
    return d if re.fullmatch(r'55[1-9][0-9][0-9]{8,9}', d) else ''

def enviar(num, grupo, nome):
    c, r = http(URL, {'acao': 'enviar', 'instance': inst, 'numero': num, 'grupo': grupo, 'nome': nome}, {'Authorization': 'Bearer ' + KEY})
    try: return json.loads(r).get('http', 0)
    except Exception: return 0

if MODO == 'teste':
    tn = norm(conta.get('test_number'))
    if not tn: salvar({'teste': 'sem_numero_de_teste'}); raise SystemExit
    a = enviar(tn, 'ativo', 'Teste'); time.sleep(5); b = enviar(tn, 'vencido', 'Teste')
    salvar({'teste': 'feito', 'http_ativo': a, 'http_vencido': b}); raise SystemExit

rows = sql(f'''select c->>'id' id, c->>'zap' zap, c->>'nome' nome,
 case when (c->>'fim')::date >= (now() at time zone 'America/Sao_Paulo')::date then 'ativo' else 'vencido' end grupo
 from public.fox_state s, jsonb_array_elements(s.payload->'clientes') c
 where s.user_id='{USER}' and c->>'status'='ativo' and (c->>'fim') ~ '^\\d{{4}}-\\d{{2}}-\\d{{2}}'
 and not exists (select 1 from public.fox_natal_envios e where e.client_id=c->>'id')''')
vistos = set(); lista = []
for r in rows:
    n = norm(r['zap'])
    if n and n not in vistos: vistos.add(n); lista.append((r['id'], n, r['grupo'], r['nome']))
    # numeros repetidos: so o primeiro recebe
cont = {'ativo': sum(1 for x in lista if x[2] == 'ativo'), 'vencido': sum(1 for x in lista if x[2] == 'vencido')}
print('pendentes', cont)
if MODO == 'contagem': salvar({'pendentes': cont, 'conectado': True}); raise SystemExit

ok = falhas = 0
for cid, num, grupo, nome in lista:
    d = sql("select to_char((now() at time zone 'America/Sao_Paulo')::date,'YYYY-MM-DD') d")[0]['d']
    if d != '2026-12-24': print('oferta encerrada'); break
    cid_q = cid.replace("'", "''")
    sql(f"insert into public.fox_natal_envios(client_id,numero,grupo) values ('{cid_q}','{num}','{grupo}') on conflict do nothing")
    code = enviar(num, grupo, nome)
    est = 'enviado' if 200 <= code < 300 else 'falhou'
    sql(f"update public.fox_natal_envios set estado='{est}', http={int(code)} where client_id='{cid_q}'")
    if est == 'enviado': ok += 1
    else: falhas += 1
    print(len(lista), 'processados', ok + falhas, 'ok', ok, 'falhas', falhas)
    if (ok + falhas) % 5 == 0: salvar({'enviados': ok, 'falhas': falhas, 'total': len(lista)})
    if falhas >= 5: print('muitas falhas'); break
    time.sleep(random.randint(30, 60))
salvar({'final': True, 'enviados': ok, 'falhas': falhas, 'total': len(lista)})
