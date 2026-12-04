-- ミスリル（m4）は1つにつき攻撃力4〜30。ほかの金属は「ランク×1〜3」、宝石は10〜20のまま。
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
    if k = 'm4' then a := a + 4 + floor(random()*27)::int; metal := true;
    elsif k like 'm_' then a := a + substr(k,2)::int * (1 + floor(random()*3))::int; metal := true;
    else a := a + 10 + floor(random()*11)::int; g := jsonb_set(g, array[k], to_jsonb(coalesce((g->>k)::int,0)+1)); end if;
    m := jsonb_set(m, array[k], to_jsonb((m->>k)::int - 1));
  end loop;
  select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into m from jsonb_each(m) where (value)::int > 0;
  update public.players set mats=m where id=p.id;
  insert into public.weapons(name,atk,gems,metal,mats,maker,maker_name,uses_max,uses_left)
    values (public._clean(p_name,'無銘',16), a, g, metal, p_mats, p.id, p.name, a*2, a*2) returning * into w;
  return jsonb_build_object('weapon',to_jsonb(w),'state',public._state(p.id));
end $$;
