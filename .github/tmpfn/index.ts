import { createClient } from 'npm:@supabase/supabase-js@2';
Deno.serve(async (req) => {
  if (req.headers.get('x-k') !== '__KEY__') return new Response('no', { status: 401 });
  const b = await req.json().catch(() => ({}));
  const base = (Deno.env.get('EVOLUTION_API_URL') || '').replace(/\/$/, '');
  const key = Deno.env.get('EVOLUTION_API_KEY') || '';
  const evo = async (m: string, p: string) => {
    const r = await fetch(base + p, { method: m, headers: { apikey: key } });
    return { s: r.status, t: (await r.text()).slice(0, 400) };
  };
  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const { data } = await admin.from('fox_whatsapp_accounts').select('user_id,instance_name');
  const out: unknown[] = [];
  for (const a of data || []) {
    const n = encodeURIComponent(a.instance_name);
    const o: Record<string, unknown> = { user: String(a.user_id).slice(0, 8), inst: a.instance_name, estado: await evo('GET', '/instance/connectionState/' + n) };
    if (b.acao === 'logout' && a.instance_name === b.instancia) o.logout = await evo('DELETE', '/instance/logout/' + n);
    if (b.acao === 'restart' && a.instance_name === b.instancia) {
      o.restart = await evo('POST', '/instance/restart/' + n);
      await new Promise((r) => setTimeout(r, 4000));
      o.depois = await evo('GET', '/instance/connectionState/' + n);
    }
    if (b.acao === 'delete' && a.instance_name === b.instancia) {
      o.restart = await evo('POST', '/instance/restart/' + n);
      await new Promise((r) => setTimeout(r, 6000));
      o.logout = await evo('DELETE', '/instance/logout/' + n);
      o.apagar = await evo('DELETE', '/instance/delete/' + n);
      await new Promise((r) => setTimeout(r, 3000));
      o.depois = await evo('GET', '/instance/connectionState/' + n);
    }
    out.push(o);
  }
  return new Response(JSON.stringify(out), { headers: { 'content-type': 'application/json' } });
});
