-- Avisos automáticos de revendedores (fiado e mensalidade), mesmo caminho dos avisos de clientes.
-- Chave Pix de cada conta (cada usuário do Gestor Fox cadastra a sua)
create table if not exists public.fox_pix(
  user_id uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  chave text not null, nome text not null default '', cidade text not null default 'BRASIL',
  atualizado timestamptz not null default now()
);
alter table public.fox_pix enable row level security;
drop policy if exists fox_pix_dono on public.fox_pix;
create policy fox_pix_dono on public.fox_pix for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
revoke all on public.fox_pix from anon;
grant select, insert, update, delete on public.fox_pix to authenticated;

drop function if exists public.fox_pix_payload(numeric);
create or replace function public.fox_pix_payload(p_valor numeric, p_chave text, p_nome text, p_cidade text)
returns text language plpgsql immutable set search_path = '' as $f$
declare
  nome text := upper(left(regexp_replace(translate(coalesce(nullif(trim(p_nome),''),'RECEBEDOR'),'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç','AAAAEEIOOOUCaaaaeeiooouc'),'[^A-Za-z0-9 ]','','g'),25));
  cidade text := upper(left(regexp_replace(translate(coalesce(nullif(trim(p_cidade),''),'BRASIL'),'ÁÀÂÃÉÊÍÓÔÕÚÇáàâãéêíóôõúç','AAAAEEIOOOUCaaaaeeiooouc'),'[^A-Za-z0-9 ]','','g'),15));
  v text := to_char(round(p_valor,2),'FM9999999990.00');
  mai text; p text; crc int := 65535; i int; j int;
begin
  mai := '0014br.gov.bcb.pix'||'01'||lpad(length(p_chave)::text,2,'0')||p_chave;
  p := '000201'||'010211'||'26'||lpad(length(mai)::text,2,'0')||mai||'52040000'||'5303986';
  if p_valor is not null and p_valor>0 then p := p||'54'||lpad(length(v)::text,2,'0')||v; end if;
  p := p||'5802BR'||'59'||lpad(length(nome)::text,2,'0')||nome||'60'||lpad(length(cidade)::text,2,'0')||cidade||'62070503***'||'6304';
  for i in 1..length(p) loop
    crc := crc # (ascii(substr(p,i,1)) << 8);
    for j in 1..8 loop
      if (crc & 32768)<>0 then crc := ((crc << 1) # 4129) & 65535; else crc := (crc << 1) & 65535; end if;
    end loop;
  end loop;
  return p||upper(lpad(to_hex(crc),4,'0'));
end $f$;

-- Texto do Pix para o fim das mensagens; vazio se a conta ainda não cadastrou a chave
create or replace function public.fox_pix_texto(p_user uuid, p_valor numeric)
returns text language sql stable security definer set search_path = '' as $f$
select coalesce((select
  E'\n\n📲 Para pagar pelo QR Code: https://foxgestor.pages.dev/?pix='||replace(to_char(round(coalesce(p_valor,0),2),'FM9999999990.00'),',','.')
  ||'&c='||replace(replace(replace(x.chave,'+','%2B'),' ','%20'),'&','%26')
  ||'&n='||replace(replace(coalesce(nullif(trim(x.nome),''),'RECEBEDOR'),' ','%20'),'&','%26')
  ||'&l='||replace(replace(coalesce(nullif(trim(x.cidade),''),'BRASIL'),' ','%20'),'&','%26')
  ||E'\n\n💳 O *Pix copia e cola* vai na mensagem logo abaixo. É só tocar e segurar para copiar 👇'
  ||'[[PIX]]'||public.fox_pix_payload(p_valor,x.chave,x.nome,x.cidade)
 from public.fox_pix x where x.user_id=p_user),'')
$f$;

create or replace function public.fox_reseller_notices(p_user uuid, p_day date)
returns table(client_id text, due_date date, offset_days integer, number text, message text)
language sql stable security definer set search_path = '' as $f$
with rec as (
  select r, x,
    case when (x->>'vence') ~ '^\d{4}-\d{2}-\d{2}$' then (x->>'vence')::date end as due,
    case when (x->>'valor') ~ '^[0-9]+(\.[0-9]+)?$' then (x->>'valor')::numeric end - coalesce((select sum((p->>'valor')::numeric) from jsonb_array_elements(case when jsonb_typeof(x->'parc')='array' then x->'parc' else '[]'::jsonb end) p where (p->>'valor') ~ '^[0-9]+(\.[0-9]+)?$'),0) as rest,
    case when (r->>'whatsapp') ~ '^\s*\+(?!55)\d' and length(regexp_replace(r->>'whatsapp','\D','','g')) between 10 and 15 then regexp_replace(r->>'whatsapp','\D','','g') else public.fox_reminder_number(r->>'whatsapp') end as phone
  from public.fox_state s
  cross join lateral jsonb_array_elements(case when jsonb_typeof(s.payload->'revendedores')='array' then s.payload->'revendedores' else '[]'::jsonb end) r
  cross join lateral jsonb_array_elements(case when jsonb_typeof(r->'recargas')='array' then r->'recargas' else '[]'::jsonb end) x
  where s.user_id=p_user and public.fox_network_allowed(p_user)
    and nullif(r->>'id','') is not null and nullif(x->>'id','') is not null
    and coalesce(r->>'avisoAuto','true')<>'false'
    and coalesce(x->>'pago','false')<>'true'
    and (x->>'valor') ~ '^[0-9]+(\.[0-9]+)?$'
), pend as (
  select *, due-p_day as delta from rec where due is not null and phone is not null and rest>0
), sel as (
  select *, case when delta in (3,0,-2) then delta end as off from pend
)
select
  'rev:'||(r->>'id')||':'||(x->>'id'), due, off, phone,
  '🦊 Olá, *'||initcap(left(split_part(coalesce(nullif(trim(r->>'nome'),''),'revendedor'),' ',1),60))||E'*! Tudo bem? 😊\n'||
  case when x->>'tipo'='mensal'
    then 'Fechamento da mensalidade de *'||to_char(to_date((x->>'mes')||'-01','YYYY-MM-DD'),'MM/YYYY')||E'*:\n'||
      coalesce((select string_agg('• '||left(i->>'servidor',60)||': '||(i->>'ativos')||' ativos × R$ '||replace(to_char(round((i->>'valor')::numeric,2),'FM9999999990.00'),'.',',')||' = R$ '||replace(to_char(round(((i->>'ativos')::numeric*(i->>'valor')::numeric),2),'FM9999999990.00'),'.',','),E'\n')
        from jsonb_array_elements(case when jsonb_typeof(x->'itens')='array' then x->'itens' else '[]'::jsonb end) i
        where (i->>'ativos') ~ '^[0-9]+$' and (i->>'valor') ~ '^[0-9]+(\.[0-9]+)?$'),'')||E'\n'
    when x->>'tipo'='outro'
    then 'Lembrete: *'||left(coalesce(nullif(x->>'descricao',''),nullif(x->>'servidor',''),'débito'),80)||E'*.\n'
    else 'Recarga de *'||left(coalesce(x->>'servidor','servidor'),60)||'*'||
      case when (x->>'qtd') ~ '^[0-9]+$' then ' ('||(x->>'qtd')||case when (x->>'qtd')='1' then ' crédito)' else ' créditos)' end else '' end||E'.\n'
  end||
  '💰 '||case when rest<(x->>'valor')::numeric then 'Falta pagar: *R$ ' else 'Valor: *R$ ' end||replace(to_char(round(rest,2),'FM9999999990.00'),'.',',')||'*'||E'\n'||
  case off
    when 3 then '⏳ Vence em *3 dias* ('||to_char(due,'DD/MM')||E').'
    when 0 then '⏳ Vence *hoje* ('||to_char(due,'DD/MM')||E').'
    else '🔴 Venceu em *'||to_char(due,'DD/MM')||E'*.'
  end||E'\n\nRealize o pagamento e envie o comprovante aqui, por gentileza. Se já pagou, desconsidere este aviso. Agradecemos muito pela parceria! 😃'||public.fox_pix_texto(p_user,rest)
from sel where off is not null;
$f$;


CREATE OR REPLACE FUNCTION public.fox_reminder_candidates(p_user uuid, p_day date)
 RETURNS TABLE(client_id text, due_date date, offset_days integer, number text, message text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
with client_notices as (
 with customers as (
  select
   c,public.fox_reminder_date(c->>'fim') as due,
   public.fox_reminder_number(c->>'zap') as phone,
   count(*) filter (where coalesce(c->>'status','ativo') in ('ativo','vencido'))
    over (partition by public.fox_reminder_number(c->>'zap')) as qtd
  from public.fox_state s
  cross join lateral jsonb_array_elements(
   case when jsonb_typeof(s.payload->'clientes')='array'
   then s.payload->'clientes' else '[]'::jsonb end
  ) c
  where s.user_id=p_user
  and public.fox_network_allowed(p_user)
 ), eligible as (
  select distinct on (c->>'id')
   c,due,phone,due-p_day as delta,qtd
  from customers
  where nullif(c->>'id','') is not null
  and phone is not null
  and due-p_day in (3,0,-2)
  and coalesce(c->>'status','ativo') in ('ativo','vencido')
  and coalesce(c->>'avisosWhatsapp','true')<>'false'
  and case due-p_day
   when 3 then coalesce(c->>'aviso3Dias','true')<>'false'
   when 0 then coalesce(c->>'avisoNoDia','true')<>'false'
   when -2 then coalesce(c->>'aviso2DiasDepois','true')<>'false'
   else false
  end
  order by c->>'id'
 )
 select
  c->>'id',due,delta,phone,
  '🦊 Olá, *'||
  initcap(left(split_part(coalesce(nullif(trim(c->>'nome'),''),'cliente'),' ',1),60))||coalesce(' ('||initcap(nullif(trim(substring(c->>'nome' from '\(([^)]*)\)')),''))||')','')
  ||E'*! Tudo bem? 😊\n'||
  case delta when -2 then 'Estamos passando para avisar que ' else 'Estamos passando somente para informar que ' end||
  case when nullif(trim(regexp_replace(c->>'plano','\s*\(\s*R\$[^)]*\)\s*$','')),'') is not null
   then 'o seu plano *'||left(trim(regexp_replace(c->>'plano','\s*\(\s*R\$[^)]*\)\s*$','')),60)||'* '
   else 'a sua assinatura ' end
  ||case when (qtd>1 or coalesce(c->>'nome','') ~* 'ponto\s*\S') and nullif(trim(initcap(coalesce(substring(regexp_replace(regexp_replace(regexp_replace(trim(coalesce(c->>'nome','')),'^\S+\s*',''),'\s*\([^)]*\)','','g'),'^(.*\s)?[-–]\s+','') from '(?i)(ponto\s*\S*)'),regexp_replace(regexp_replace(regexp_replace(trim(coalesce(c->>'nome','')),'^\S+\s*',''),'\s*\([^)]*\)','','g'),'^(.*\s)?[-–]\s+','')))),'') is not null
   then '(ponto: *'||left(trim(initcap(coalesce(substring(regexp_replace(regexp_replace(regexp_replace(trim(coalesce(c->>'nome','')),'^\S+\s*',''),'\s*\([^)]*\)','','g'),'^(.*\s)?[-–]\s+','') from '(?i)(ponto\s*\S*)'),regexp_replace(regexp_replace(regexp_replace(trim(coalesce(c->>'nome','')),'^\S+\s*',''),'\s*\([^)]*\)','','g'),'^(.*\s)?[-–]\s+','')))),40)||'*) ' else '' end
  ||case delta
   when 3 then 'vence em *3 dias* ('||to_char(due,'DD/MM')||').'
   when 0 then 'vence *hoje* ('||to_char(due,'DD/MM')||').'
   else 'venceu em *'||to_char(due,'DD/MM')||'*.'
  end
  ||case when (c->>'valor') ~ '^[0-9]+(\.[0-9]+)?$' and (c->>'valor')::numeric>0
   then E'\n💰 '||case when delta<0 then 'Valor para renovar' else 'Valor da renovação' end
    ||': *R$ '||replace(to_char(round((c->>'valor')::numeric,2),'FM9999999990.00'),'.',',')||'*'
   else '' end
  ||E'\n\n'||
  case delta
   when 3 then 'Se puder, já deixe a renovação em dia para continuar assistindo sem interrupção. Realize o pagamento e envie o comprovante aqui, por gentileza!'
   when 0 then 'Realize o pagamento e envie o comprovante aqui, por gentileza!'
   else 'Para voltar a assistir, é só realizar o pagamento e enviar o comprovante aqui, por gentileza. Qualquer dúvida, estamos à disposição!'
  end
  ||E'\nSe já pagou, desconsidere este aviso. Agradecemos muito pela parceria! 😃'
  ||public.fox_pix_texto(p_user,case when (c->>'valor') ~ '^[0-9]+(\.[0-9]+)?$' then (c->>'valor')::numeric else 0 end)
 from eligible
)
select * from client_notices
union all
select * from public.fox_reseller_notices(p_user,p_day)
union all
select
 'fox-subscription:'||a.user_id::text,
 s.due_date,s.due_date-p_day,
 public.fox_reminder_number(a.whatsapp),
 'Olá, '||
 left(coalesce(nullif(trim(a.name),''),'revenda'),100)
 ||'! 🦊'||E'\n'||
 case s.due_date-p_day
  when 3 then 'Sua assinatura do Gestor Fox vence em 3 dias, em '
  when 0 then 'Sua assinatura do Gestor Fox vence hoje, '
  else 'Sua assinatura do Gestor Fox venceu há 2 dias, em '
 end
 ||to_char(s.due_date,'DD/MM/YYYY')
 ||E'.\nMensalidade: R$ '
 ||replace(s.amount::text,'.',',')||E'.\n'||
 case
  when s.trust_until>now() then
   'Acesso liberado em confiança até '||
   to_char(
    s.trust_until at time zone 'America/Sao_Paulo',
    'DD/MM/YYYY HH24:MI'
   )||' (Brasília). '
  when now()<(
   (s.due_date+time '18:00')
   at time zone 'America/Sao_Paulo'
  ) then
   'O acesso ao painel será bloqueado às 18h do dia do vencimento (Brasília). '
  else
   'O acesso ao painel está bloqueado até a confirmação do pagamento. '
 end
 ||'Fale conosco por aqui para renovar. Se já renovou, desconsidere este aviso. Gestor Fox.'
from public.fox_subscriptions s
join public.fox_accounts a on a.user_id=s.user_id
where p_user='84560942-007c-4291-8f8a-a64466adb345'::uuid
and a.role='revenda'
and a.active
and a.archived_at is null
and public.fox_network_allowed(a.parent_id)
and s.notify
and s.due_date-p_day in (3,0,-2)
and p_day>=a.access_start
and public.fox_reminder_number(a.whatsapp) is not null;
$function$;

-- Fotos das compras dos clientes (separadas do estado principal para não pesar a sincronização)
create table if not exists public.fox_compras_fotos(
  id text primary key,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  compra_id text not null,
  dados text not null,
  criado timestamptz not null default now()
);
create index if not exists fox_compras_fotos_compra_idx on public.fox_compras_fotos(user_id, compra_id);
alter table public.fox_compras_fotos enable row level security;
drop policy if exists fox_compras_fotos_dono on public.fox_compras_fotos;
create policy fox_compras_fotos_dono on public.fox_compras_fotos for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
revoke all on public.fox_compras_fotos from anon;
grant select, insert, delete on public.fox_compras_fotos to authenticated;
