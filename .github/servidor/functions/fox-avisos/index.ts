import { createClient } from 'npm:@supabase/supabase-js@2';
function serviceKey() {
  const keys = JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS') || '{}');
  const key = keys.default || Object.values(keys)[0] || Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (typeof key !== 'string' || !key) {
    throw Error('configuration');
  }
  return key;
}
function sameToken(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for(let i = 0; i < a.length; i++){
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}
export async function handle(req) {
  const reply = (status, body)=>Response.json(body, {
      status,
      headers: {
        'Cache-Control': 'no-store'
      }
    });
  const token = Deno.env.get('FOX_AUTOMATION_TOKEN') || '';
  if (req.method !== 'POST') {
    return reply(405, {
      error: 'method'
    });
  }
  if (token.length < 40 || !sameToken(req.headers.get('x-fox-token') || '', token)) {
    return reply(401, {
      error: 'unauthorized'
    });
  }
  let stage = 'configuration';
  try {
    const base = Deno.env.get('EVOLUTION_API_URL') || '';
    const apiKey = Deno.env.get('EVOLUTION_API_KEY') || '';
    const parsed = new URL(base);
    if (parsed.protocol !== 'https:' || parsed.username || parsed.password || parsed.search || parsed.hash || !apiKey) {
      throw Error('configuration');
    }
    const admin = createClient(Deno.env.get('SUPABASE_URL'), serviceKey(), {
      auth: {
        persistSession: false
      }
    });
    const evolution = (path, body)=>fetch(base.replace(/\/$/, '') + path, {
        method: body ? 'POST' : 'GET',
        redirect: 'error',
        headers: {
          apikey: apiKey,
          'Content-Type': 'application/json'
        },
        ...body ? {
          body: JSON.stringify(body)
        } : {},
        signal: AbortSignal.timeout(body ? 10000 : 3000)
      });
    const hour = Number(new Intl.DateTimeFormat('en', {
      timeZone: 'America/Sao_Paulo',
      hour: '2-digit',
      hourCycle: 'h23'
    }).format(new Date()));
    if (hour < 9 || hour >= 18) {
      return reply(200, {
        processed: 0,
        window: false
      });
    }
    stage = 'enqueue';
    const queued = await admin.rpc('fox_enqueue_reminders');
    if (queued.error) throw Error('database');
    stage = 'accounts';
    const accounts = await admin.rpc('fox_whatsapp_worker_accounts', {
      p_kind: 'reminder'
    });
    if (accounts.error || !Array.isArray(accounts.data)) {
      throw Error('database');
    }
    let processed = 0;
    let disconnected = 0;
    const started = Date.now();
    for(let round = 0; round < 6 && processed < 6 && Date.now() - started < 45000; round++){
      const before = processed;
      for (const account of accounts.data){
        if (processed >= 6 || Date.now() - started > 45000) break;
        if (typeof account.user_id !== 'string' || typeof account.instance_name !== 'string' || !account.instance_name) continue;
        const instance = encodeURIComponent(account.instance_name);
        stage = 'connection';
        try {
          const connection = await evolution('/instance/connectionState/' + instance);
          if (!connection.ok || (await connection.json())?.instance?.state !== 'open') {
            disconnected++;
            continue;
          }
        } catch  {
          disconnected++;
          continue;
        }
        if (Date.now() - started > 48000) break;
        stage = 'claim';
        const claimed = await admin.rpc('fox_claim_reminder', {
          p_user: account.user_id
        });
        if (claimed.error) throw Error('database');
        const job = claimed.data;
        if (!job) continue;
        stage = 'send';
        let state = 'unknown';
        let status = null;
        try {
          if (job.instance !== account.instance_name || !/^55[1-9][0-9][0-9]{8,9}$/.test(job.number) || typeof job.message !== 'string') {
            state = 'failed';
          } else {
            const partes = job.message.split('[[PIX]]');
            const response = await evolution('/message/sendText/' + instance, {
              number: job.number,
              text: partes[0].trim()
            });
            status = response.status;
            state = response.ok ? 'accepted' : 'failed';
            const codigo = (partes[1] || '').trim();
            if (response.ok && codigo) {
              try {
                await new Promise((resolve)=>setTimeout(resolve, 1500));
                await evolution('/message/sendText/' + instance, {
                  number: job.number,
                  text: codigo
                });
              } catch  {}
            }
          }
        } catch  {
          state = 'unknown';
        }
        stage = 'finish';
        const finished = await admin.rpc('fox_finish_reminder', {
          p_id: job.id,
          p_token: job.token,
          p_state: state,
          p_status: status
        });
        if (finished.error || finished.data !== true) {
          throw Error('database');
        }
        processed++;
      }
      if (processed === before || processed >= 6 || Date.now() - started > 39000) break;
      await new Promise((resolve)=>setTimeout(resolve, 5100));
    }
    return reply(200, {
      processed,
      disconnected
    });
  } catch  {
    console.error('FOX_AVISOS', stage);
    return reply(500, {
      error: stage
    });
  }
}
Deno.serve(handle);
