create table if not exists public.fox_natal_envios(
  client_id text primary key, numero text not null, grupo text not null,
  estado text not null default 'enviando', http int, criado timestamptz not null default now());
alter table public.fox_natal_envios enable row level security;
