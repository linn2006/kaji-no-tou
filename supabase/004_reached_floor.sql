-- その日に到達した最高階を記録し、街から直通で行けるようにする。持ち帰りの量の制限は外す。
alter table public.players add column reached_day date, add column reached_floor int not null default 1;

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
    'today',public._today(),'in_trip',p.trip_started is not null,
    'reached',case when p.reached_day=public._today() then p.reached_floor else 1 end);
end $$;

create or replace function public.reach_floor(p_token text, p_floor int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; f int := least(greatest(coalesce(p_floor,1),1),10); t date := public._today();
begin
  p := public._lock_player(p_token);
  if p.reached_day is distinct from t then
    update public.players set reached_day=t, reached_floor=f where id=p.id;
  elsif f > p.reached_floor then
    update public.players set reached_floor=f where id=p.id;
  end if;
  return jsonb_build_object('reached',greatest(f,case when p.reached_day=t then p.reached_floor else 1 end));
end $$;

create or replace function public.end_trip(p_token text, p_bag jsonb, p_dead boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; r record; m jsonb; ok boolean := true;
begin
  p := public._lock_player(p_token);
  m := p.mats;
  if p.trip_started is null then ok := false;
  elsif not coalesce(p_dead,false) then
    for r in select key, value from jsonb_each_text(coalesce(p_bag,'{}'::jsonb)) loop
      if r.key not in ('m1','m2','m3','m4','ruby','emerald','sapphire','diamond','amber') or r.value !~ '^[0-9]{1,4}$' then ok := false; exit; end if;
    end loop;
    if ok then
      for r in select key, value from jsonb_each_text(p_bag) loop
        if r.value::int > 0 then m := jsonb_set(m, array[r.key], to_jsonb(coalesce((m->>r.key)::int,0) + r.value::int)); end if;
      end loop;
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
  public.use_weapon(text,int), public.reach_floor(text,int)
  to anon, authenticated;
