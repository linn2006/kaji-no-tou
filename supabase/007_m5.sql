-- 追加素材 m5
create or replace function public.craft(p_token text, p_mats text[], p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; k text; a int := 0; metal boolean := false; g jsonb := '{}'::jsonb; m jsonb; w public.weapons;
begin
  p := public._lock_player(p_token);
  if coalesce(array_length(p_mats,1),0) <> 3 then raise exception 'need_three'; end if;
  foreach k in array p_mats loop
    if k not in ('m1','m2','m3','m4','m5','ruby','emerald','sapphire','diamond','amber') then raise exception 'bad_material'; end if;
  end loop;
  if exists(select 1 from (select x, count(*) c from unnest(p_mats) x group by x) s where s.c > coalesce((p.mats->>s.x)::int,0)) then
    raise exception 'not_enough';
  end if;
  m := p.mats;
  foreach k in array p_mats loop
    if k = 'm1' then a := a + 1 + floor(random()*3)::int; metal := true;
    elsif k = 'm2' then a := a + 4 + floor(random()*9)::int; metal := true;
    elsif k = 'm3' then a := a + 9 + floor(random()*19)::int; metal := true;
    elsif k = 'm4' then a := a + 10 + floor(random()*25)::int; metal := true;
    elsif k = 'm5' then a := a + case when random() < 0.7 then 1 else 40 end; metal := true;
    else a := a + 10 + floor(random()*11)::int; g := jsonb_set(g, array[k], to_jsonb(coalesce((g->>k)::int,0)+1)); end if;
    m := jsonb_set(m, array[k], to_jsonb((m->>k)::int - 1));
  end loop;
  select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into m from jsonb_each(m) where (value)::int > 0;
  update public.players set mats=m where id=p.id;
  insert into public.weapons(name,atk,gems,metal,mats,maker,maker_name,uses_max,uses_left)
    values (public._clean(p_name,'無銘',16), a, g, metal, p_mats, p.id, p.name, a*2, a*2) returning * into w;
  return jsonb_build_object('weapon',to_jsonb(w),'state',public._state(p.id));
end $$;

create or replace function public.end_trip(p_token text, p_bag jsonb, p_dead boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; r record; m jsonb; ok boolean := true; broke text := null;
begin
  p := public._lock_player(p_token);
  m := p.mats;
  if p.trip_started is null then ok := false;
  elsif coalesce(p_dead,false) then
    select name into broke from public.weapons where id=p.rented and renter=p.id and broken_at is null;
    if broke is not null then perform public._break(p.rented, p.id); end if;
  else
    for r in select key, value from jsonb_each_text(coalesce(p_bag,'{}'::jsonb)) loop
      if r.key not in ('m1','m2','m3','m4','m5','ruby','emerald','sapphire','diamond','amber') or r.value !~ '^[0-9]{1,4}$' then ok := false; exit; end if;
    end loop;
    if ok then
      for r in select key, value from jsonb_each_text(p_bag) loop
        if r.value::int > 0 then m := jsonb_set(m, array[r.key], to_jsonb(coalesce((m->>r.key)::int,0) + r.value::int)); end if;
      end loop;
    end if;
  end if;
  update public.players set mats=m, trip_started=null, trip_uses=0, trip_weapon=null where id=p.id;
  update public.weapons set rent_until=now()+interval '60 minutes' where id=p.rented and renter=p.id;
  return public._state(p.id) || jsonb_build_object('accepted', ok and not coalesce(p_dead,false), 'broken_weapon', broke);
end $$;
