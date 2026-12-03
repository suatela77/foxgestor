alter table public.fox_reminder_jobs add column if not exists tentativas integer not null default 0;
alter table public.fox_renewal_jobs add column if not exists tentativas integer not null default 0;

create or replace function public.fox_retry_failed() returns integer
language plpgsql security definer set search_path = '' as $f$
declare n integer := 0; k integer; h integer := extract(hour from now() at time zone 'America/Sao_Paulo');
begin
  -- agradecimentos de renovação: reenvia falhas do servidor (5xx) até 3 vezes, dentro de 24 h
  update public.fox_renewal_jobs
     set state = 'queued', claim_token = null, finished_at = null, tentativas = tentativas + 1
   where state = 'failed' and http_status >= 500 and tentativas < 3
     and created_at > now() - interval '24 hours'
     and finished_at < now() - interval '3 minutes';
  get diagnostics k = row_count; n := n + k;
  -- avisos de vencimento: só dentro da janela de envio (9h–12h) e no mesmo dia
  if h >= 9 and h < 12 then
    update public.fox_reminder_jobs
       set state = 'queued', claim_token = null, finished_at = null, tentativas = tentativas + 1
     where state = 'failed' and http_status >= 500 and tentativas < 3
       and send_date = (now() at time zone 'America/Sao_Paulo')::date
       and finished_at < now() - interval '3 minutes';
    get diagnostics k = row_count; n := n + k;
  end if;
  return n;
end $f$;

select cron.unschedule(jobid) from cron.job where jobname = 'fox-reenvio-falhas';
select cron.schedule('fox-reenvio-falhas', '*/3 * * * *', 'select public.fox_retry_failed();');
