-- V8 additive migration. Apply only with V8 deployment.
create table public.poker_profiles(
 group_id uuid not null references public.poker_groups(id),
 player_id uuid primary key references public.poker_players(id),
 avatar text not null default '♠' check (avatar in ('♠','♥','♦','♣','👑','🃏','🦊','🐺','🦁','🐻','😎','🎩')),
 photo text check(photo is null or (length(photo)<=50000 and photo ~ '^data:image/jpeg;base64,[A-Za-z0-9+/]+={0,2}$')),
 share_photo boolean not null default false,
 archived boolean not null default false
);
create table public.poker_hall(
 id uuid primary key default gen_random_uuid(), group_id uuid not null references public.poker_groups(id),
 game_id uuid references public.poker_games(id), player_id uuid references public.poker_players(id),
 title text not null check(length(title) between 1 and 100), description text not null default '' check(length(description)<=500),
 photo text not null check(length(photo)<=220000 and photo ~ '^data:image/jpeg;base64,[A-Za-z0-9+/]+={0,2}$'),
 created_at timestamptz not null default now()
);
create table public.poker_payment_links(
 id uuid primary key default gen_random_uuid(),group_id uuid not null references public.poker_groups(id),
 name text not null check(length(name) between 1 and 80), url text not null check(length(url)<=2000 and url ~ '^https://([A-Za-z0-9-]+\.)*(payboxapp\.com|paybox\.co\.il)(/|$)')
);
create table public.poker_round_returns(
 id uuid primary key default gen_random_uuid(),group_id uuid not null references public.poker_groups(id),
 game_id uuid not null references public.poker_games(id),player_id uuid not null references public.poker_players(id),
 amount_cents integer not null check(amount_cents>=0), returned_at timestamptz not null default clock_timestamp()
);
create table public.poker_reconciliations(
 game_id uuid primary key references public.poker_games(id),group_id uuid not null references public.poker_groups(id),
 shortage_cents integer not null check(shortage_cents>0),
 deductions jsonb not null check(jsonb_typeof(deductions)='array'),
 snapshot jsonb not null, reason text not null check(length(reason) between 1 and 500),
 created_at timestamptz not null default clock_timestamp()
);
alter table public.poker_profiles enable row level security;
alter table public.poker_hall enable row level security;
alter table public.poker_payment_links enable row level security;
alter table public.poker_round_returns enable row level security;
alter table public.poker_reconciliations enable row level security;
revoke all on public.poker_profiles,public.poker_hall,public.poker_payment_links,public.poker_round_returns,public.poker_reconciliations from public,anon,authenticated;
grant select,insert,update,delete on public.poker_profiles,public.poker_hall,public.poker_payment_links to authenticated;
grant select on public.poker_round_returns,public.poker_reconciliations to authenticated;
create policy owner_profiles on public.poker_profiles for all to authenticated using(poker_private.access_role(group_id)='owner') with check(poker_private.access_role(group_id)='owner' and exists(select 1 from public.poker_players p where p.id=player_id and p.group_id=poker_profiles.group_id));
create policy owner_hall on public.poker_hall for all to authenticated using(poker_private.access_role(group_id)='owner') with check(poker_private.access_role(group_id)='owner' and (game_id is null or exists(select 1 from public.poker_games g where g.id=game_id and g.group_id=poker_hall.group_id)) and (player_id is null or exists(select 1 from public.poker_players p where p.id=player_id and p.group_id=poker_hall.group_id)));
create policy owner_payment_links on public.poker_payment_links for all to authenticated using(poker_private.access_role(group_id)='owner') with check(poker_private.access_role(group_id)='owner');
create policy owner_round_returns on public.poker_round_returns for select to authenticated using(poker_private.access_role(group_id)='owner');
create policy owner_reconciliations on public.poker_reconciliations for select to authenticated using(poker_private.access_role(group_id)='owner');
grant update(name) on public.poker_players to authenticated;
create policy owner_rename_player on public.poker_players for update to authenticated using(poker_private.access_role(group_id)='owner') with check(poker_private.access_role(group_id)='owner');
-- Make the archive limit concurrency safe; no image data in audit tables.
create function poker_private.limit_media() returns trigger language plpgsql set search_path='' as $$
begin
 perform pg_advisory_xact_lock(hashtextextended(new.group_id::text,0));
 if tg_table_name='poker_hall' and tg_op='INSERT' and (select count(*) from public.poker_hall where group_id=new.group_id)>=100 then raise exception 'Gallery limit: 100 images'; end if;
 return new;
end $$;
create trigger limit_hall before insert on public.poker_hall for each row execute function poker_private.limit_media();
-- The immutable prior return records keep historical totals intact when a player restarts.
create function poker_private.reopen_player(p_game uuid,p_player uuid,p_reset boolean) returns void language plpgsql security definer set search_path='' as $$
declare gid uuid; amount integer;
begin
 select g.group_id into gid from public.poker_games g join public.poker_groups gr on gr.id=g.group_id where g.id=p_game and g.ended_at is null and gr.owner_id=auth.uid() for update of g;
 if not found then raise insufficient_privilege; end if;
 select amount_cents into amount from public.poker_cashouts where game_id=p_game and player_id=p_player and group_id=gid;
 if not found then raise exception 'Player has not finished'; end if;
 if p_reset then insert into public.poker_round_returns(group_id,game_id,player_id,amount_cents) values(gid,p_game,p_player,amount); end if;
 delete from public.poker_cashouts where game_id=p_game and player_id=p_player and group_id=gid;
end $$;
revoke all on function poker_private.reopen_player(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function poker_private.reopen_player(uuid,uuid,boolean) to authenticated;
create function public.poker_reopen_player(p_game uuid,p_player uuid,p_reset boolean) returns void language sql set search_path='' as $$select poker_private.reopen_player(p_game,p_player,p_reset)$$;
revoke all on function public.poker_reopen_player(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.poker_reopen_player(uuid,uuid,boolean) to authenticated;
create function poker_private.game_snapshot(p_game uuid) returns jsonb language sql stable set search_path='' as $$
select coalesce(jsonb_agg(jsonb_build_array(r.player_id,
 (select coalesce(sum(e.amount_cents),0) from public.poker_entries e where e.game_id=p_game and e.player_id=r.player_id and not e.voided),
 (select c.amount_cents from public.poker_cashouts c where c.game_id=p_game and c.player_id=r.player_id),
 (select coalesce(sum(rr.amount_cents),0) from public.poker_round_returns rr where rr.game_id=p_game and rr.player_id=r.player_id)) order by r.player_id),'[]'::jsonb)
 from public.poker_roster r where r.game_id=p_game
$$;
revoke all on function poker_private.game_snapshot(uuid) from public,anon,authenticated;
create function poker_private.save_reconciliation(p_game uuid,p_shortage integer,p_deductions jsonb,p_reason text) returns void language plpgsql security definer set search_path='' as $$
declare gid uuid; snap jsonb; item record; net bigint; total bigint; returned bigint;
begin
 select g.group_id into gid from public.poker_games g join public.poker_groups gr on gr.id=g.group_id where g.id=p_game and g.ended_at is null and gr.owner_id=auth.uid() for update of g;
 if not found then raise insufficient_privilege; end if;
 if p_shortage=0 then delete from public.poker_reconciliations where game_id=p_game; return; end if;
 if p_shortage<0 or jsonb_typeof(p_deductions) is distinct from 'array' or length(trim(p_reason)) not between 1 and 500 then raise exception 'Invalid reconciliation'; end if;
 snap:=poker_private.game_snapshot(p_game);
 if jsonb_array_length(snap)=0 or exists(select 1 from jsonb_array_elements(snap) x where x->2='null'::jsonb) then raise exception 'Count all players first'; end if;
 select sum((x->>1)::bigint),sum((x->>2)::bigint+(x->>3)::bigint) into total,returned from jsonb_array_elements(snap) x;
 if total<>returned then raise exception 'Resolve chip count discrepancy before cash reconciliation'; end if;
 if (select count(distinct d.player_id) from jsonb_to_recordset(p_deductions) d(player_id uuid,amount_cents integer))<>jsonb_array_length(p_deductions) or (select coalesce(sum(d.amount_cents),0) from jsonb_to_recordset(p_deductions) d(player_id uuid,amount_cents integer))<>p_shortage then raise exception 'Deductions must sum exactly to shortage'; end if;
 for item in select * from jsonb_to_recordset(p_deductions) d(player_id uuid,amount_cents integer) loop
   select (x->>2)::bigint+(x->>3)::bigint-(x->>1)::bigint into net from jsonb_array_elements(snap) x where x->>0=item.player_id::text;
   if not found or item.amount_cents is null or item.amount_cents<=0 or net<item.amount_cents then raise exception 'Deduction exceeds positive net'; end if;
 end loop;
 insert into public.poker_reconciliations(game_id,group_id,shortage_cents,deductions,snapshot,reason) values(p_game,gid,p_shortage,p_deductions,snap,trim(p_reason)) on conflict(game_id) do update set shortage_cents=excluded.shortage_cents,deductions=excluded.deductions,snapshot=excluded.snapshot,reason=excluded.reason,created_at=clock_timestamp();
end $$;
revoke all on function poker_private.save_reconciliation(uuid,integer,jsonb,text) from public,anon,authenticated;
grant execute on function poker_private.save_reconciliation(uuid,integer,jsonb,text) to authenticated;
create function public.poker_save_reconciliation(p_game uuid,p_shortage integer,p_deductions jsonb,p_reason text) returns void language sql set search_path='' as $$select poker_private.save_reconciliation(p_game,p_shortage,p_deductions,p_reason)$$;
revoke all on function public.poker_save_reconciliation(uuid,integer,jsonb,text) from public,anon,authenticated;
grant execute on function public.poker_save_reconciliation(uuid,integer,jsonb,text) to authenticated;
-- Expand the existing scoped projection without exposing photos lacking consent or payment links.
create or replace function poker_private.read_live_game(p_token uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object(
 'game',jsonb_build_object('id',g.id,'started_at',g.started_at,'ended_at',g.ended_at,'buyin_cents',g.buyin_cents,'buyin_chips',g.buyin_chips),
 'players',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'seat_no',r.seat_no,'avatar',coalesce(pr.avatar,'♠'),'photo_rev',case when pr.share_photo then md5(pr.photo) else null end) order by r.seat_no nulls last,p.name) from public.poker_roster r join public.poker_players p on p.id=r.player_id and p.group_id=r.group_id left join public.poker_profiles pr on pr.player_id=p.id and pr.group_id=r.group_id where r.game_id=g.id and r.group_id=g.group_id),'[]'::jsonb),
 'entries',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'player_id',e.player_id,'game_id',g.id,'amount_cents',e.amount_cents,'created_at',e.created_at,'voided',e.voided,'batch_id',e.batch_id) order by e.created_at,e.id) from public.poker_entries e where e.game_id=g.id and e.group_id=g.group_id),'[]'::jsonb),
 'cashouts',coalesce((select jsonb_agg(jsonb_build_object('player_id',c.player_id,'game_id',g.id,'amount_cents',c.amount_cents)) from public.poker_cashouts c where c.game_id=g.id and c.group_id=g.group_id),'[]'::jsonb),
 'round_returns',coalesce((select jsonb_agg(jsonb_build_object('player_id',rr.player_id,'game_id',g.id,'amount_cents',rr.amount_cents,'returned_at',rr.returned_at)) from public.poker_round_returns rr where rr.game_id=g.id and rr.group_id=g.group_id),'[]'::jsonb),
 'reconciliations',coalesce((select jsonb_agg(jsonb_build_object('game_id',g.id,'shortage_cents',r.shortage_cents,'deductions',r.deductions,'snapshot',r.snapshot)) from public.poker_reconciliations r where r.game_id=g.id and r.snapshot=poker_private.game_snapshot(g.id)),'[]'::jsonb))
 from poker_private.live_links l join public.poker_games g on g.id=l.game_id where l.token=p_token
$$;
create trigger audit_round_returns after insert on public.poker_round_returns for each row execute function poker_private.audit_change();
create trigger audit_reconciliation after insert or update or delete on public.poker_reconciliations for each row execute function poker_private.audit_change();
create function poker_private.read_live_photos(p_token uuid) returns jsonb language sql stable security definer set search_path='' as $$
select coalesce(jsonb_agg(jsonb_build_object('player_id',p.player_id,'photo',p.photo,'photo_rev',md5(p.photo))), '[]'::jsonb)
from poker_private.live_links l join public.poker_roster r on r.game_id=l.game_id join public.poker_profiles p on p.player_id=r.player_id and p.group_id=r.group_id
where l.token=p_token and p.share_photo and p.photo is not null
$$;
revoke all on function poker_private.read_live_photos(uuid) from public,anon,authenticated;
grant execute on function poker_private.read_live_photos(uuid) to anon,authenticated;
create function public.poker_read_live_photos(p_token uuid) returns jsonb language sql stable set search_path='' as $$select poker_private.read_live_photos(p_token)$$;
revoke all on function public.poker_read_live_photos(uuid) from public,anon,authenticated;
grant execute on function public.poker_read_live_photos(uuid) to anon,authenticated;
notify pgrst,'reload schema';
