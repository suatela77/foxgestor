do $$ begin
raise exception 'PROBE: %', (
 select string_agg(p.proname||'('||pg_get_function_identity_arguments(p.oid)||')', ' | ' order by p.proname)
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='public' and (p.proname ilike '%renew%' or p.proname ilike '%reminder%' or p.proname ilike '%save_state%' or p.proname ilike '%thank%')
) || ' || TABLES: ' || (select string_agg(table_name,',') from information_schema.tables where table_schema='public' and table_name ilike 'fox_%');
end $$;
