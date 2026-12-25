import { createClient } from 'npm:@supabase/supabase-js@2';
const USER = '84560942-007c-4291-8f8a-a64466adb345';
const DIA = '2026-12-24';
const RAW = 'https://raw.githubusercontent.com/suatela77/foxgestor/main/.github/natal/';
function serviceKey() {
  const keys = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}');
  const key = keys.default || Object.values(keys)[0] || Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (typeof key !== 'string' || !key) throw Error('configuration');
  return key;
}
function same(a, b) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
const reply = (s, b) => Response.json(b, { status: s, headers: { 'Cache-Control': 'no-store' } });
function numero(z) {
  let d = String(z || '').replace(/\D/g, '');
  if (d.length === 10 || d.length === 11) d = '55' + d;
  return /^55[1-9][0-9][0-9]{8,9}$/.test(d) ? d : '';
}
function primeiro(n) {
  const p = String(n || '').trim().split(/\s+/)[0] || '';
  return p ? p.charAt(0).toUpperCase() + p.slice(1).toLowerCase() : '';
}
Deno.serve(async (req) => {
  if (req.method !== 'POST') return reply(405, { error: 'method' });
  const auth = (req.headers.get('authorization') || '').replace(/^Bearer /, '');
  let key;
  try { key = serviceKey(); } catch { return reply(500, { error: 'configuration' }); }
  const todas = [key, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || '', ...Object.values(JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}')).map(String)].filter((k) => k);
  if (!auth || !todas.some((k) => same(auth, k))) return reply(401, { error: 'unauthorized' });
  let stage = 'start';
  try {
    const body = await req.json().catch(() => ({}));
    const acao = body.acao;
    const base = (Deno.env.get('EVOLUTION_API_URL') || '').replace(/\/$/, '');
    const apiKey = Deno.env.get('EVOLUTION_API_KEY') || '';
    if (!base.startsWith('https://') || !apiKey) throw Error('configuration');
    const admin = createClient(Deno.env.get('SUPABASE_URL'), key, { auth: { persistSession: false } });
    const evo = (path, b) => fetch(base + path, {
      method: b ? 'POST' : 'GET', redirect: 'error',
      headers: { apikey: apiKey, 'Content-Type': 'application/json' },
      ...(b ? { body: JSON.stringify(b) } : {}),
      signal: AbortSignal.timeout(30000),
    });
    stage = 'conta';
    const acc = await admin.from('fox_whatsapp_accounts').select('instance_name,test_number').eq('user_id', USER).maybeSingle();
    if (acc.error || !acc.data?.instance_name) throw Error('conta');
    const inst = encodeURIComponent(acc.data.instance_name);
    stage = 'conexao';
    const cs = await evo('/instance/connectionState/' + inst);
    const st = cs.ok ? (await cs.json())?.instance?.state : null;
    if (st !== 'open') return reply(200, { conectado: false });
    const hoje = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Sao_Paulo' }).format(new Date());
    stage = 'dados';
    const s = await admin.from('fox_state').select('payload').eq('user_id', USER).maybeSingle();
    if (s.error || !Array.isArray(s.data?.payload?.clientes)) throw Error('dados');
    const feitos = await admin.from('fox_natal_envios').select('client_id,numero');
    if (feitos.error) throw Error('tabela');
    const idsFeitos = new Set(feitos.data.map((x) => x.client_id));
    const numFeitos = new Set(feitos.data.map((x) => x.numero));
    const lista = [];
    for (const c of s.data.payload.clientes) {
      if (c.status !== 'ativo') continue;
      const n = numero(c.zap);
      if (!n) continue;
      const fim = String(c.fim || '').slice(0, 10);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(fim)) continue;
      lista.push({ id: String(c.id), n, nome: primeiro(c.nome), grupo: fim >= hoje ? 'ativo' : 'vencido' });
    }
    const pendentes = lista.filter((c) => !idsFeitos.has(c.id) && !numFeitos.has(c.n));
    const conta = (g) => pendentes.filter((c) => c.grupo === g).length;
    const legenda = (c) => c.grupo === 'ativo'
      ? `Olá${c.nome ? ', ' + c.nome : ''}! 🎄 Feliz Natal da família Fox!`
      : `Olá${c.nome ? ', ' + c.nome : ''}! 🎁 Retorno de Natal: 3 meses por apenas R$ 50, somente hoje! Responda "EU QUERO" para garantir. Boas festas! 🎄`;
    const enviar = (n, grupo, cap) => evo('/message/sendMedia/' + inst, {
      number: n, mediatype: 'image', mimetype: 'image/png',
      caption: cap, media: RAW + (grupo === 'ativo' ? 'ativos.png' : 'retorno.png'),
      fileName: 'natal.png',
    });
    if (acao === 'contagem') {
      return reply(200, { conectado: true, ativos_pendentes: conta('ativo'), vencidos_pendentes: conta('vencido'), ja_enviados: feitos.data.length });
    }
    if (acao === 'teste') {
      const tn = numero(acc.data.test_number);
      if (!tn) return reply(200, { teste: 'sem_numero_de_teste' });
      stage = 'teste';
      const a = await enviar(tn, 'ativo', legenda({ grupo: 'ativo', nome: 'Teste' }));
      await new Promise((r) => setTimeout(r, 4000));
      const b = await enviar(tn, 'vencido', legenda({ grupo: 'vencido', nome: 'Teste' }));
      return reply(200, { teste: 'feito', http_ativo: a.status, http_vencido: b.status });
    }
    if (acao === 'proximo') {
      if (hoje !== DIA) return reply(200, { fim: true, motivo: 'oferta_encerrada' });
      const c = pendentes[0];
      if (!c) return reply(200, { fim: true, motivo: 'sem_pendentes' });
      stage = 'reservar';
      const ins = await admin.from('fox_natal_envios').insert({ client_id: c.id, numero: c.n, grupo: c.grupo, estado: 'enviando' });
      if (ins.error) return reply(200, { fim: false, pulado: true });
      stage = 'enviar';
      let http = 0;
      try { const r = await enviar(c.n, c.grupo, legenda(c)); http = r.status; } catch { http = 0; }
      await admin.from('fox_natal_envios').update({ estado: http >= 200 && http < 300 ? 'enviado' : 'falhou', http }).eq('client_id', c.id);
      return reply(200, { fim: false, grupo: c.grupo, http, restantes: pendentes.length - 1 });
    }
    return reply(400, { error: 'acao' });
  } catch {
    console.error('FOX_NATAL', stage);
    return reply(500, { error: stage });
  }
});
