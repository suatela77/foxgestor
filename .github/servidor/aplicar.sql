-- Agradecimento automático quando o revendedor de servidor paga (total ou parcial).
-- Usa a mesma fila dos agradecimentos de renovação (fox_renewal_jobs), com envio imediato.
create or replace function public.fox_reseller_thanks(p_old jsonb, p_new jsonb)
returns table(receipt_id text, rid text, rname text, due date, phone text, message text)
language sql stable security definer set search_path = '' as $f$
with nw as (
  select r->>'id' as rid, x->>'id' as xid, r, x,
    case when jsonb_typeof(x->'parc')='array' then x->'parc' else '[]'::jsonb end as parc,
    (x->>'pago')='true' as pg
  from jsonb_array_elements(case when jsonb_typeof(p_new->'revendedores')='array' then p_new->'revendedores' else '[]'::jsonb end) r
  cross join lateral jsonb_array_elements(case when jsonb_typeof(r->'recargas')='array' then r->'recargas' else '[]'::jsonb end) x
  where nullif(r->>'id','') is not null and nullif(x->>'id','') is not null
    and coalesce(r->>'avisoAuto','true')<>'false'
), od as (
  select r->>'id' as rid, x->>'id' as xid,
    case when jsonb_typeof(x->'parc')='array' then x->'parc' else '[]'::jsonb end as parc,
    (x->>'pago')='true' as pg
  from jsonb_array_elements(case when jsonb_typeof(p_old->'revendedores')='array' then p_old->'revendedores' else '[]'::jsonb end) r
  cross join lateral jsonb_array_elements(case when jsonb_typeof(r->'recargas')='array' then r->'recargas' else '[]'::jsonb end) x
  where nullif(r->>'id','') is not null and nullif(x->>'id','') is not null
), cmp as (
  select nw.*, 
    coalesce((select sum((p->>'valor')::numeric) from jsonb_array_elements(nw.parc) p where (p->>'valor') ~ '^[0-9]+(\.[0-9]+)?$'),0) as soma_nova,
    coalesce((select sum((p->>'valor')::numeric) from jsonb_array_elements(od.parc) p where (p->>'valor') ~ '^[0-9]+(\.[0-9]+)?$'),0) as soma_antiga,
    jsonb_array_length(nw.parc) as np, jsonb_array_length(od.parc) as nop, od.pg as pg_antes
  from nw join od on od.rid=nw.rid and od.xid=nw.xid
  where jsonb_array_length(nw.parc)>jsonb_array_length(od.parc)
    and coalesce(nw.parc->(jsonb_array_length(nw.parc)-1)->>'agradecer','')='true'
), calc as (
  select *, case when (x->>'valor') ~ '^[0-9]+(\.[0-9]+)?$' then (x->>'valor')::numeric end as total,
    case when r->>'whatsapp' ~ '^\s*\+(?!55)\d' and length(regexp_replace(r->>'whatsapp','\D','','g')) between 10 and 15
      then regexp_replace(r->>'whatsapp','\D','','g') else public.fox_reminder_number(r->>'whatsapp') end as fone
  from cmp
)
select 'pg:'||rid||':'||xid||':'||np||':'||pg::text, rid,
  coalesce(nullif(trim(r->>'nome'),''),'revendedor'),
  (now() at time zone 'America/Sao_Paulo')::date, fone,
  '🦊 Olá, *'||upper(left(split_part(coalesce(nullif(trim(r->>'nome'),''),'revendedor'),' ',1),60))||'*! ✅'||E'\n'||
  'Recebemos o seu pagamento'||
  case when soma_nova-soma_antiga>0 then ' de *R$ '||replace(to_char(round(soma_nova-soma_antiga,2),'FM9999999990.00'),'.',',')||'*' else '' end||
  ' ('||case when x->>'tipo'='mensal' and (x->>'mes') ~ '^\d{4}-\d{2}$' then 'mensalidade de '||to_char(to_date((x->>'mes')||'-01','YYYY-MM-DD'),'MM/YYYY')
        when x->>'tipo'='outro' then left(coalesce(nullif(x->>'descricao',''),nullif(x->>'servidor',''),'débito'),80)
        else 'recarga de '||left(coalesce(nullif(x->>'servidor',''),'servidor'),60) end||').'||E'\n'||
  case when pg or total is null or soma_nova>=total-0.004 then '🎉 Está tudo quitado!'
       else '💰 Ainda falta *R$ '||replace(to_char(round(total-soma_nova,2),'FM9999999990.00'),'.',',')||'*.' end||E'\n'||
  'Agradecemos muito pela parceria! 💚'
from calc where fone is not null;
$f$;

create or replace function public.fox_queue_reseller_thanks() returns trigger
language plpgsql security definer set search_path = '' as $f$
declare added integer := 0;
begin
  if not public.fox_automation_allowed(new.user_id) then return new; end if;
  insert into public.fox_renewal_jobs(user_id,receipt_id,client_id,client_name,due_date,number,message)
  select new.user_id, t.receipt_id, 'rev:'||t.rid, left(t.rname,100), t.due, t.phone, t.message
  from public.fox_reseller_thanks(old.payload,new.payload) t
  on conflict(user_id,receipt_id) do nothing;
  get diagnostics added = row_count;
  if added>0 then begin perform public.fox_invoke_renewals(); exception when others then raise log 'FOX_THANKS_KICK_FAILED'; end; end if;
  return new;
exception when others then
  raise log 'FOX_THANKS_FAILED';
  return new;
end $f$;

drop trigger if exists fox_queue_reseller_thanks on public.fox_state;
create trigger fox_queue_reseller_thanks after update of payload on public.fox_state
  for each row execute function public.fox_queue_reseller_thanks();

-- Os agradecimentos de revendedor (client_id 'rev:...') eram cancelados pela fila porque ela só conhece clientes finais.
create or replace function public.fox_claim_renewal(p_user uuid) returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare s public.fox_reminder_settings; j public.fox_renewal_jobs; c jsonb; instance text; token uuid;
begin
  select * into s from public.fox_reminder_settings where user_id=p_user for update;
  if not found or s.next_send_at>now() then return null; end if;
  if not public.fox_automation_allowed(p_user) then return null; end if;
  select instance_name into instance from public.fox_whatsapp_accounts where user_id=p_user;
  if instance is null then return null; end if;
  update public.fox_renewal_jobs set state='unknown',finished_at=now() where user_id=p_user and state='sending' and attempted_at<now()-interval '5 minutes';
  for j in select * from public.fox_renewal_jobs where user_id=p_user and state='queued' order by created_at,id for update skip locked limit 100 loop
    if j.client_id like 'rev:%' then
      if j.created_at<now()-interval '24 hours' or not exists(
        select 1 from public.fox_state st
        cross join lateral jsonb_array_elements(case when jsonb_typeof(st.payload->'revendedores')='array' then st.payload->'revendedores' else '[]'::jsonb end) r
        where st.user_id=p_user and 'rev:'||(r->>'id')=j.client_id and coalesce(r->>'avisoAuto','true')<>'false'
      ) then
        update public.fox_renewal_jobs set state='cancelled',finished_at=now() where id=j.id; continue;
      end if;
    else
      select x into c from public.fox_state st cross join lateral jsonb_array_elements(st.payload->'clientes') x where st.user_id=p_user and x->>'id'=j.client_id limit 1;
      if c is null or coalesce(c->>'notificarRenovacao','true')='false' or c->>'status' is distinct from 'ativo'
         or public.fox_reminder_date(c->>'fim') is distinct from j.due_date
         or public.fox_reminder_number(c->>'zap') is distinct from j.number
         or j.created_at<now()-interval '24 hours' then
        update public.fox_renewal_jobs set state='cancelled',finished_at=now() where id=j.id; continue;
      end if;
    end if;
    token:=gen_random_uuid();
    update public.fox_renewal_jobs set state='sending',claim_token=token,attempted_at=now() where id=j.id;
    update public.fox_reminder_settings set next_send_at=now()+interval '5 seconds' where user_id=p_user;
    return jsonb_build_object('id',j.id,'token',token,'number',j.number,'message',j.message,'instance',instance);
  end loop;
  return null;
end $function$;

-- Reenfileira o agradecimento do teste (o mais recente cancelado) e dispara o envio.
update public.fox_renewal_jobs set state='queued', finished_at=null
 where id=(select id from public.fox_renewal_jobs where client_id like 'rev:%' and state='cancelled' and created_at>now()-interval '2 hours' order by created_at desc limit 1);
do $$ begin perform public.fox_invoke_renewals(); exception when others then null; end $$;

do $$ declare o jsonb; n jsonb; n2 jsonb; out text; begin
 o:='{"revendedores":[{"id":"r1","nome":"MARCO ANTONIO","whatsapp":"22981101833","recargas":[{"id":"x1","tipo":"recarga","servidor":"LISTA UNITV","valor":100,"parc":[],"pago":false,"vence":"2026-12-06"}]}]}';
 n:='{"revendedores":[{"id":"r1","nome":"MARCO ANTONIO","whatsapp":"22981101833","recargas":[{"id":"x1","tipo":"recarga","servidor":"LISTA UNITV","valor":100,"parc":[{"data":"2026-12-13","valor":100,"agradecer":true}],"pago":true,"pagoEm":"2026-12-13","vence":""}]}]}';
 n2:='{"revendedores":[{"id":"r1","nome":"MARCO ANTONIO","whatsapp":"22981101833","recargas":[{"id":"x1","tipo":"recarga","servidor":"LISTA UNITV","valor":100,"parc":[{"data":"2026-12-13","valor":40}],"pago":false,"vence":"2026-12-06"}]}]}';
 select string_agg(receipt_id||' | '||phone||' | '||message, E'\n=====\n') into out from (select * from public.fox_reseller_thanks(o,n) union all select * from public.fox_reseller_thanks(o,n2) union all select * from public.fox_reseller_thanks(n,n)) q;
 raise exception 'TESTE: %', coalesce(out,'(nenhuma mensagem)');
end $$;
