-- その日はじめて10階の魔物を倒した人を「今日の制覇者」として記録する。
create table public.champions(
  day date primary key,
  player uuid references public.players(id) on delete set null,
  name text not null,
  at timestamptz not null default now()
);
alter table public.champions enable row level security;
create policy champions_read on public.champions for select to anon, authenticated using (true);
revoke all on public.champions from anon, authenticated;
grant select on public.champions to anon, authenticated;

create or replace function public.claim_champion(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; t date := public._today(); c public.champions;
begin
  p := public._lock_player(p_token);
  insert into public.champions(day, player, name) values (t, p.id, p.name) on conflict (day) do nothing;
  select * into c from public.champions where day = t;
  return jsonb_build_object('day',c.day,'name',c.name,'at',c.at,'mine',c.player = p.id);
end $$;
revoke execute on function public.claim_champion(text) from public;
grant execute on function public.claim_champion(text) to anon, authenticated;
