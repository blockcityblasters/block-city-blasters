-- 08: play history for the Grown-ups page (last time played, how many times, total time)
alter table public.players add column if not exists last_seen timestamptz;
alter table public.players add column if not exists plays int not null default 0;
alter table public.players add column if not exists play_secs int not null default 0;
grant select (last_seen, plays, play_secs) on public.players to authenticated;

-- each approved player can only bump their own numbers, a little at a time
create or replace function public.touch_play(p_new boolean, p_secs int) returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  update public.players
     set plays = plays + case when p_new and (last_seen is null or last_seen < now() - interval '10 minutes') then 1 else 0 end,
         play_secs = play_secs + greatest(0, least(coalesce(p_secs, 0), 120)),
         last_seen = now()
   where id = auth.uid() and status = 'approved';
end $$;
revoke execute on function public.touch_play(boolean, int) from public, anon;
grant execute on function public.touch_play(boolean, int) to authenticated;

-- moving to a new device with the picture password keeps the play history too
create or replace function public.claim(p_nick text, p_pin text) returns text language plpgsql security definer set search_path = public, extensions as $$
declare me uuid := auth.uid(); r record; any_locked boolean := false;
begin
  if me is null then return 'no'; end if;
  for r in select * from public.players where lower(nick) = lower(trim(p_nick)) and status = 'approved' and pin_hash is not null loop
    if r.locked_until is not null and r.locked_until > now() then any_locked := true; continue; end if;
    if r.pin_hash = crypt(p_pin, r.pin_hash) then
      if r.id = me then return 'ok'; end if;
      delete from public.players where id = me;
      insert into public.players(id, nick, pic, status, req_no, device, grownup, pin_hash, has_pin, voice, last_seen, plays, play_secs)
        values (me, r.nick, r.pic, 'approved', r.req_no, r.device, r.grownup, r.pin_hash, true, r.voice, r.last_seen, r.plays, r.play_secs);
      delete from public.saves where uid = me;
      update public.saves set uid = me where uid = r.id;
      update public.weekly set uid = me where uid = r.id;
      delete from public.players where id = r.id;
      return 'ok';
    else
      update public.players set fails = case when fails + 1 >= 5 then 0 else fails + 1 end,
        locked_until = case when fails + 1 >= 5 then now() + interval '15 minutes' else locked_until end where id = r.id;
    end if;
  end loop;
  return case when any_locked then 'locked' else 'wrong' end;
end $$;
revoke execute on function public.claim(text, text) from public, anon;
grant execute on function public.claim(text, text) to authenticated;
