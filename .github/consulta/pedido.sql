select coalesce(c->>'status','(vazio)') as status,
  case when (c->>'fim') ~ '^\d{4}-\d{2}-\d{2}' then (case when (c->>'fim')::date >= (now() at time zone 'America/Sao_Paulo')::date then 'em dia' else 'vencido' end) else 'sem data' end as situacao,
  case when regexp_replace(coalesce(c->>'zap',''),'\D','','g') ~ '^(55)?[1-9][0-9]9?[0-9]{8}$' then 'zap ok' else 'zap invalido' end as zap,
  count(*) as qtd
from public.fox_state p, jsonb_array_elements(p.payload->'clientes') c
where p.user_id='84560942-007c-4291-8f8a-a64466adb345'
group by 1,2,3 order by 1,2,3
