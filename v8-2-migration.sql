alter table public.poker_roster drop constraint poker_roster_seat_no_check;
alter table public.poker_roster add constraint poker_roster_seat_no_check check(seat_no between 1 and 11);
CREATE OR REPLACE FUNCTION poker_private.guard_game_child()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare finish timestamptz; guest uuid;
begin
 if poker_private.access_role(new.group_id) is distinct from 'owner' then raise insufficient_privilege using message='Manager only'; end if;
 select ended_at into finish from public.poker_games where id=new.game_id and group_id=new.group_id for update;
 if not found or finish is not null then raise exception 'Game is closed or missing'; end if;
 if tg_table_name='poker_roster' then
   select guest_game_id into guest from public.poker_players where id=new.player_id and group_id=new.group_id;
   if guest is not null and guest<>new.game_id then raise exception 'Guest belongs to another game'; end if;
   if tg_op='INSERT' then
     if (select count(*) from public.poker_roster where game_id=new.game_id) >=11 then raise exception 'Table is full (11 players)'; end if;
     if new.seat_no is null then select n into new.seat_no from generate_series(1,11) n where not exists(select 1 from public.poker_roster r where r.game_id=new.game_id and r.seat_no=n) order by n limit 1; end if;
   end if;
 end if;
 if tg_table_name='poker_entries' then
   if exists(select 1 from public.poker_cashouts where game_id=new.game_id and player_id=new.player_id) then raise exception 'Player has finished'; end if;
   if tg_op='UPDATE' then if old.voided or not new.voided then raise exception 'Only one-way entry cancellation is allowed'; end if; end if;
 end if;
 return new;
end $function$;
create function public.poker_void_entries(p_game uuid,p_player uuid,p_ids uuid[]) returns integer language plpgsql security invoker set search_path='' as $$
declare gid uuid; cutoff timestamptz; n integer; actual uuid[];
begin
 select group_id into gid from public.poker_games where id=p_game and ended_at is null for update;
 if not found or poker_private.access_role(gid) is distinct from 'owner' then raise insufficient_privilege using message='Manager only or game closed';end if;
 if exists(select 1 from public.poker_cashouts where game_id=p_game and player_id=p_player) then raise exception 'Player has finished';end if;
 n:=coalesce(cardinality(p_ids),0);
 if n<1 or n>100 then raise exception 'Choose 1 to 100 entries';end if;
 select max(returned_at) into cutoff from public.poker_round_returns where game_id=p_game and player_id=p_player;
 select array_agg(id order by created_at desc,id desc) into actual from (select id,created_at from public.poker_entries where game_id=p_game and player_id=p_player and not voided and (cutoff is null or created_at>cutoff) order by created_at desc,id desc limit n) q;
 if actual is distinct from p_ids then raise exception 'Entries changed; refresh and try again';end if;
 update public.poker_entries set voided=true where game_id=p_game and player_id=p_player and id=any(p_ids) and not voided;
 if not found then raise exception 'No entries cancelled';end if;
 return n;
end $$;
revoke all on function public.poker_void_entries(uuid,uuid,uuid[]) from public,anon,authenticated;
grant execute on function public.poker_void_entries(uuid,uuid,uuid[]) to authenticated;
notify pgrst,'reload schema';