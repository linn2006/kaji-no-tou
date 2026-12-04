-- 鍛冶の塔: Supabase schema
-- 新しいプロジェクトで作り直すときは、SQL Editor でこのファイルをそのまま実行する。
-- 方針: テーブルは外から直接書き換えられない。変更はすべて下の関数（合言葉で本人確認）を通す。

create table public.players(
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique,
  name text not null default '名無しの冒険者',
  mats jsonb not null default '{}'::jsonb,
  rented uuid,
  trip_started timestamptz,
  created_at timestamptz not null default now()
);
create table public.weapons(
  id uuid primary key default gen_random_uuid(),
  name text not null,
  atk int not null,
  gems jsonb not null default '{}'::jsonb,
  metal boolean not null default false,
  mats text[] not null,
  maker uuid references public.players(id) on delete set null,
  maker_name text not null,
  renter uuid references public.players(id) on delete set null,
  renter_name text,
  rent_until timestamptz,
  created_at timestamptz not null default now()
);
alter table public.players add constraint players_rented_fk foreign key (rented) references public.weapons(id) on delete set null;
create index weapons_created_idx on public.weapons(created_at desc);
create table public.maps(
  day date not null,
  floor int not null,
  data jsonb not null,
  created_at timestamptz not null default now(),
  primary key(day,floor)
);

alter table public.players enable row level security;
alter table public.weapons enable row level security;
alter table public.maps enable row level security;
create policy weapons_read on public.weapons for select to anon, authenticated using (true);
create policy maps_read on public.maps for select to anon, authenticated using (true);
revoke all on public.players, public.weapons, public.maps from anon, authenticated;
grant select on public.weapons, public.maps to anon, authenticated;

-- helpers (not callable from the API)
create or replace function public._hash(t text) returns text language sql immutable set search_path = public as
$$ select encode(sha256(convert_to(coalesce(t,''),'UTF8')),'hex') $$;
create or replace function public._clean(t text, dflt text, maxlen int) returns text language sql immutable set search_path = public as
$$ select coalesce(nullif(left(btrim(regexp_replace(coalesce(t,''),'[[:cntrl:]]','','g')),maxlen),''),dflt) $$;
create or replace function public._today() returns date language sql stable set search_path = public as
$$ select (now() at time zone 'Asia/Tokyo')::date $$;
create or replace function public._lock_player(p_token text) returns public.players
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  select * into p from public.players where token_hash = public._hash(p_token) for update;
  if not found then raise exception 'unknown_player'; end if;
  return p;
end $$;
create or replace function public._state(p_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  select * into p from public.players where id = p_id;
  if p.rented is not null and not exists(select 1 from public.weapons where id=p.rented and renter=p.id) then
    update public.players set rented=null where id=p.id; p.rented := null;
  end if;
  return jsonb_build_object('id',p.id,'name',p.name,'mats',p.mats,'rented',p.rented,
    'weapon',(select to_jsonb(w) from public.weapons w where w.id=p.rented),
    'today',public._today(),'in_trip',p.trip_started is not null);
end $$;

-- API
create or replace function public.register(p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t text := replace(gen_random_uuid()::text || gen_random_uuid()::text,'-',''); pid uuid;
begin
  insert into public.players(token_hash,name) values (public._hash(t), public._clean(p_name,'名無しの冒険者',12)) returning id into pid;
  return public._state(pid) || jsonb_build_object('token',t);
end $$;

create or replace function public.get_state(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin p := public._lock_player(p_token); return public._state(p.id); end $$;

create or replace function public.set_name(p_token text, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; n text := public._clean(p_name,'名無しの冒険者',12);
begin
  p := public._lock_player(p_token);
  update public.players set name=n where id=p.id;
  update public.weapons set maker_name=n where maker=p.id;
  update public.weapons set renter_name=n where renter=p.id;
  return public._state(p.id);
end $$;

create or replace function public.craft(p_token text, p_mats text[], p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; k text; a int := 0; metal boolean := false; g jsonb := '{}'::jsonb; m jsonb; w public.weapons;
begin
  p := public._lock_player(p_token);
  if coalesce(array_length(p_mats,1),0) <> 3 then raise exception 'need_three'; end if;
  foreach k in array p_mats loop
    if k not in ('m1','m2','m3','m4','ruby','emerald','sapphire','diamond','amber') then raise exception 'bad_material'; end if;
  end loop;
  if exists(select 1 from (select x, count(*) c from unnest(p_mats) x group by x) s where s.c > coalesce((p.mats->>s.x)::int,0)) then
    raise exception 'not_enough';
  end if;
  m := p.mats;
  foreach k in array p_mats loop
    if k like 'm_' then a := a + substr(k,2)::int * (1 + floor(random()*3))::int; metal := true;
    else a := a + 10 + floor(random()*11)::int; g := jsonb_set(g, array[k], to_jsonb(coalesce((g->>k)::int,0)+1)); end if;
    m := jsonb_set(m, array[k], to_jsonb((m->>k)::int - 1));
  end loop;
  select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into m from jsonb_each(m) where (value)::int > 0;
  update public.players set mats=m where id=p.id;
  insert into public.weapons(name,atk,gems,metal,mats,maker,maker_name)
    values (public._clean(p_name,'無銘',16), a, g, metal, p_mats, p.id, p.name) returning * into w;
  return jsonb_build_object('weapon',to_jsonb(w),'state',public._state(p.id));
end $$;

create or replace function public.rent(p_token text, p_weapon uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; w public.weapons;
begin
  p := public._lock_player(p_token);
  if p.rented is not null and exists(select 1 from public.weapons where id=p.rented and renter=p.id) then raise exception 'already_renting'; end if;
  update public.weapons set renter=p.id, renter_name=p.name, rent_until=now()+interval '60 minutes'
    where id=p_weapon and (renter is null or rent_until < now() or renter=p.id) returning * into w;
  if not found then raise exception 'busy'; end if;
  update public.players set rented=w.id where id=p.id;
  return public._state(p.id);
end $$;

create or replace function public.give_back(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  p := public._lock_player(p_token);
  update public.weapons set renter=null, renter_name=null, rent_until=null where id=p.rented and renter=p.id;
  update public.players set rented=null where id=p.id;
  return public._state(p.id);
end $$;

create or replace function public.start_trip(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  p := public._lock_player(p_token);
  update public.players set trip_started=now() where id=p.id;
  update public.weapons set rent_until=now()+interval '60 minutes' where id=p.rented and renter=p.id;
  return public._state(p.id);
end $$;

create or replace function public.end_trip(p_token text, p_bag jsonb, p_dead boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; dur numeric; r record; n int; total int := 0; gems int := 0; m jsonb; ok boolean := true;
begin
  p := public._lock_player(p_token);
  m := p.mats;
  if p.trip_started is null then ok := false;
  elsif not coalesce(p_dead,false) then
    dur := extract(epoch from now() - p.trip_started);
    for r in select key, value from jsonb_each_text(coalesce(p_bag,'{}'::jsonb)) loop
      if r.key not in ('m1','m2','m3','m4','ruby','emerald','sapphire','diamond','amber') or r.value !~ '^[0-9]{1,4}$' then ok := false; exit; end if;
      n := r.value::int; total := total + n; if r.key not like 'm_' then gems := gems + n; end if;
    end loop;
    if ok and (total > floor(dur/2) + 3 or gems > ceil((total-gems)*0.25) + 1) then ok := false; end if;
    if ok then
      for r in select key, value from jsonb_each_text(p_bag) loop
        if r.value::int > 0 then m := jsonb_set(m, array[r.key], to_jsonb(coalesce((m->>r.key)::int,0) + r.value::int)); end if;
      end loop;
    end if;
  end if;
  update public.players set mats=m, trip_started=null where id=p.id;
  update public.weapons set rent_until=now()+interval '60 minutes' where id=p.rented and renter=p.id;
  return public._state(p.id) || jsonb_build_object('accepted', ok and not coalesce(p_dead,false));
end $$;

create or replace function public.save_map(p_day date, p_floor int, p_data jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n int; t date := public._today();
begin
  if p_day < t - 1 or p_day > t + 1 or p_floor < 1 or p_floor > 10 then raise exception 'bad_map'; end if;
  n := 20 + 6*(p_floor-1);
  if jsonb_typeof(p_data->'rows') <> 'array' or jsonb_array_length(p_data->'rows') <> n then raise exception 'bad_map'; end if;
  if exists(select 1 from jsonb_array_elements_text(p_data->'rows') x where length(x) <> n or x !~ '^[#.UD]+$') then raise exception 'bad_map'; end if;
  if octet_length(p_data::text) > 20000 then raise exception 'bad_map'; end if;
  insert into public.maps(day,floor,data) values (p_day,p_floor,p_data) on conflict do nothing;
  delete from public.maps where day < t - 7;
  return (select data from public.maps where day=p_day and floor=p_floor);
end $$;

-- who may call what
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.register(text), public.get_state(text), public.set_name(text,text),
  public.craft(text,text[],text), public.rent(text,uuid), public.give_back(text),
  public.start_trip(text), public.end_trip(text,jsonb,boolean), public.save_map(date,int,jsonb)
  to anon, authenticated;
