select k as chave, jsonb_typeof(p.payload->k) as tipo,
  case when jsonb_typeof(p.payload->k)='array' then jsonb_array_length(p.payload->k) end as qtd,
  case when jsonb_typeof(p.payload->k)='array' and jsonb_array_length(p.payload->k)>0 and jsonb_typeof(p.payload->k->0)='object' then (select string_agg(x,',') from jsonb_object_keys(p.payload->k->0) x) end as campos
from public.fox_state p, jsonb_object_keys(p.payload) k
where p.user_id='84560942-007c-4291-8f8a-a64466adb345'
