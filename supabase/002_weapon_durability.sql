-- 使用回数（攻撃力×2）。戦闘1回ごとに1減り、0で破壊。壊れた武器は貸し出さない。
alter table public.weapons
  add column uses_max int,
  add column uses_left int,
  add column broken_by uuid references public.players(id) on delete set null,
  add column broken_by_name text,
  add column broken_at timestamptz;
update public.weapons set uses_max = atk*2, uses_left = atk*2;
alter table public.weapons alter column uses_max set not null, alter column uses_left set not null;
alter table public.players add column trip_uses int not null default 0, add column trip_weapon uuid;

create or replace function public._break(p_weapon uuid, p_player uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.weapons set uses_left=0, broken_at=now(), broken_by=p_player,
    broken_by_name=(select name from public.players where id=p_player), renter=null, renter_name=null, rent_until=null
    where id=p_weapon and broken_at is null;
  update public.players set rented=null where rented=p_weapon;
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
  insert into public.weapons(name,atk,gems,metal,mats,maker,maker_name,uses_max,uses_left)
    values (public._clean(p_name,'無銘',16), a, g, metal, p_mats, p.id, p.name, a*2, a*2) returning * into w;
  return jsonb_build_object('weapon',to_jsonb(w),'state',public._state(p.id));
end $$;

create or replace function public.rent(p_token text, p_weapon uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; w public.weapons;
begin
  p := public._lock_player(p_token);
  if p.rented is not null and exists(select 1 from public.weapons where id=p.rented and renter=p.id) then raise exception 'already_renting'; end if;
  if exists(select 1 from public.weapons where id=p_weapon and broken_at is not null) then raise exception 'broken'; end if;
  update public.weapons set renter=p.id, renter_name=p.name, rent_until=now()+interval '60 minutes'
    where id=p_weapon and broken_at is null and (renter is null or rent_until < now() or renter=p.id) returning * into w;
  if not found then raise exception 'busy'; end if;
  update public.players set rented=w.id where id=p.id;
  return public._state(p.id);
end $$;

create or replace function public.start_trip(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players;
begin
  p := public._lock_player(p_token);
  perform public._state(p.id); -- drops a rental that someone else has taken over
  update public.players set trip_started=now(), trip_uses=0,
    trip_weapon=(select id from public.weapons where id=players.rented and renter=players.id and broken_at is null) where id=p.id;
  update public.weapons set rent_until=now()+interval '60 minutes' where id=p.rented and renter=p.id;
  return public._state(p.id);
end $$;

-- 戦闘が始まるたびに呼ぶ。借りている武器の使用回数を1減らし、0なら破壊する。
create or replace function public.use_weapon(p_token text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; w public.weapons;
begin
  p := public._lock_player(p_token);
  update public.weapons set uses_left=uses_left-1
    where id=p.rented and renter=p.id and broken_at is null and uses_left>0 returning * into w;
  if not found then return jsonb_build_object('used',false); end if;
  update public.players set trip_uses=trip_uses+1 where id=p.id;
  if w.uses_left <= 0 then perform public._break(w.id, p.id); end if;
  return jsonb_build_object('used',true,'left',greatest(w.uses_left,0),'broken',w.uses_left<=0);
end $$;

create or replace function public.end_trip(p_token text, p_bag jsonb, p_dead boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; dur numeric; r record; n int; total int := 0; gems int := 0; m jsonb; ok boolean := true; deficit int; w public.weapons;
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
      -- 1回の勝利で金属は必ず1つ。使用回数の記録より勝利が多ければ、その分を武器から減らす。
      deficit := (total - gems) - p.trip_uses;
      if deficit > 0 and p.trip_weapon is not null then
        update public.weapons set uses_left=greatest(uses_left-deficit,0)
          where id=p.trip_weapon and renter=p.id and broken_at is null returning * into w;
        if found and w.uses_left <= 0 then perform public._break(w.id, p.id); end if;
      end if;
    end if;
  end if;
  update public.players set mats=m, trip_started=null, trip_uses=0, trip_weapon=null where id=p.id;
  update public.weapons set rent_until=now()+interval '60 minutes' where id=p.rented and renter=p.id;
  return public._state(p.id) || jsonb_build_object('accepted', ok and not coalesce(p_dead,false));
end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.register(text), public.get_state(text), public.set_name(text,text),
  public.craft(text,text[],text), public.rent(text,uuid), public.give_back(text),
  public.start_trip(text), public.end_trip(text,jsonb,boolean), public.save_map(date,int,jsonb),
  public.use_weapon(text)
  to anon, authenticated;
