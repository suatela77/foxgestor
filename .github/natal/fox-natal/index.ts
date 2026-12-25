const RAW = 'https://raw.githubusercontent.com/suatela77/foxgestor/main/.github/natal/';
function serviceKeys() {
  const out = [Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || ''];
  try { for (const v of Object.values(JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}'))) out.push(String(v)); } catch { /* */ }
  return out.filter((k) => k);
}
function same(a, b) {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}
const reply = (s, b) => Response.json(b, { status: s, headers: { 'Cache-Control': 'no-store' } });
Deno.serve(async (req) => {
  if (req.method !== 'POST') return reply(405, { error: 'method' });
  const auth = (req.headers.get('authorization') || '').replace(/^Bearer /, '');
  if (!auth || !serviceKeys().some((k) => same(auth, k))) return reply(401, { error: 'unauthorized' });
  let stage = 'start';
  try {
    const b = await req.json().catch(() => ({}));
    const base = (Deno.env.get('EVOLUTION_API_URL') || '').replace(/\/$/, '');
    const apiKey = Deno.env.get('EVOLUTION_API_KEY') || '';
    if (!base.startsWith('https://') || !apiKey) throw Error('configuration');
    if (!/^[A-Za-z0-9_.-]{1,80}$/.test(String(b.instance || ''))) return reply(400, { error: 'instance' });
    const inst = encodeURIComponent(b.instance);
    const evo = (path, body) => fetch(base + path, {
      method: body ? 'POST' : 'GET', redirect: 'error',
      headers: { apikey: apiKey, 'Content-Type': 'application/json' },
      ...(body ? { body: JSON.stringify(body) } : {}),
      signal: AbortSignal.timeout(40000),
    });
    stage = 'conexao';
    const cs = await evo('/instance/connectionState/' + inst);
    const st = cs.ok ? (await cs.json())?.instance?.state : null;
    if (b.acao === 'contagem') return reply(200, { conectado: st === 'open' });
    if (st !== 'open') return reply(200, { conectado: false, http: 0 });
    if (!/^55[1-9][0-9][0-9]{8,9}$/.test(String(b.numero || ''))) return reply(400, { error: 'numero' });
    const grupo = b.grupo === 'ativo' ? 'ativo' : 'vencido';
    const nome = String(b.nome || '').replace(/[^\p{L}\s'-]/gu, '').trim().split(/\s+/)[0] || '';
    const n = nome ? nome.charAt(0).toUpperCase() + nome.slice(1).toLowerCase() : '';
    const legenda = grupo === 'ativo'
      ? `Olá${n ? ', ' + n : ''}! 🎄 Feliz Natal da família Fox!`
      : `Olá${n ? ', ' + n : ''}! 🎁 Retorno de Natal: 3 meses por apenas R$ 50, somente hoje! Responda "EU QUERO" para garantir. Boas festas! 🎄`;
    stage = 'envio';
    const r = await evo('/message/sendMedia/' + inst, {
      number: b.numero, mediatype: 'image', mimetype: 'image/png',
      caption: legenda, media: RAW + (grupo === 'ativo' ? 'ativos.png' : 'retorno.png'), fileName: 'natal.png',
    });
    return reply(200, { conectado: true, http: r.status });
  } catch {
    console.error('FOX_NATAL', stage);
    return reply(500, { error: stage });
  }
});
