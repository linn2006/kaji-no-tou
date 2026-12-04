-- 使用回数は「攻撃が当たるたびに1」減らす。クライアントは戦闘の終わりに当てた回数をまとめて送る。
-- 帰還時の「勝利数との照合」はやめる。
drop function if exists public.use_weapon(text);
create or replace function public.use_weapon(p_token text, p_n int default 1) returns jsonb
language plpgsql security definer set search_path = public as $$
declare p public.players; w public.weapons; n int := least(greatest(coalesce(p_n,1),0),999);
begin
  p := public._lock_player(p_token);
  if n = 0 then return jsonb_build_object('used',false); end if;
  update public.weapons set uses_left=greatest(uses_left-n,0)
    where id=p.rented and renter=p.id and broken_at is null returning * into w;
  if not found then return jsonb_build_object('used',false); end if;
  if w.uses_left <= 0 then perform public._break(w.id, p.id); end if;
  return jsonb_build_object('used',true,'left',w.uses_left,'broken',w.uses_left<=0);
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
  update public.players set mats=m, trip_started=null, trip_uses=0, trip_weapon=null where id=p.id;
  update public.weapons set rent_until=now()+interval '60 minutes' where id=p.rented and renter=p.id;
  return public._state(p.id) || jsonb_build_object('accepted', ok and not coalesce(p_dead,false));
end $$;

revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.register(text), public.get_state(text), public.set_name(text,text),
  public.craft(text,text[],text), public.rent(text,uuid), public.give_back(text),
  public.start_trip(text), public.end_trip(text,jsonb,boolean), public.save_map(date,int,jsonb),
  public.use_weapon(text,int)
  to anon, authenticated;
