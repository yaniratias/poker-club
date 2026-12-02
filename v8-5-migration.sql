-- Preserve old rows as a reversible archive. Only the selected group is reset.
alter table public.poker_groups add column history_reset_at timestamptz;
CREATE OR REPLACE FUNCTION poker_private.read_live_game(p_token uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select jsonb_build_object(
 'game',jsonb_build_object('id',g.id,'started_at',g.started_at,'ended_at',g.ended_at,'buyin_cents',g.buyin_cents,'buyin_chips',g.buyin_chips),
 'players',coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'seat_no',r.seat_no,'avatar',coalesce(pr.avatar,'♠'),'photo_rev',case when pr.share_photo then md5(pr.photo) else null end) order by r.seat_no nulls last,p.name) from public.poker_roster r join public.poker_players p on p.id=r.player_id and p.group_id=r.group_id left join public.poker_profiles pr on pr.player_id=p.id and pr.group_id=r.group_id where r.game_id=g.id and r.group_id=g.group_id),'[]'::jsonb),
 'entries',coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'player_id',e.player_id,'game_id',g.id,'amount_cents',e.amount_cents,'created_at',e.created_at,'voided',e.voided,'batch_id',e.batch_id) order by e.created_at,e.id) from public.poker_entries e where e.game_id=g.id and e.group_id=g.group_id),'[]'::jsonb),
 'cashouts',coalesce((select jsonb_agg(jsonb_build_object('player_id',c.player_id,'game_id',g.id,'amount_cents',c.amount_cents)) from public.poker_cashouts c where c.game_id=g.id and c.group_id=g.group_id),'[]'::jsonb),
 'round_returns',coalesce((select jsonb_agg(jsonb_build_object('player_id',rr.player_id,'game_id',g.id,'amount_cents',rr.amount_cents,'returned_at',rr.returned_at)) from public.poker_round_returns rr where rr.game_id=g.id and rr.group_id=g.group_id),'[]'::jsonb),
 'reconciliations',coalesce((select jsonb_agg(jsonb_build_object('game_id',g.id,'shortage_cents',r.shortage_cents,'deductions',r.deductions,'snapshot',r.snapshot)) from public.poker_reconciliations r where r.game_id=g.id and r.snapshot=poker_private.game_snapshot(g.id)),'[]'::jsonb))
 from poker_private.live_links l join public.poker_games g on g.id=l.game_id join public.poker_groups gr on gr.id=g.group_id where l.token=p_token and (gr.history_reset_at is null or g.started_at>=gr.history_reset_at)
$function$;
CREATE OR REPLACE FUNCTION poker_private.read_live_photos(p_token uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
select coalesce(jsonb_agg(jsonb_build_object('player_id',p.player_id,'photo',p.photo,'photo_rev',md5(p.photo))), '[]'::jsonb)
from poker_private.live_links l join public.poker_roster r on r.game_id=l.game_id join public.poker_profiles p on p.player_id=r.player_id and p.group_id=r.group_id
join public.poker_games g on g.id=l.game_id join public.poker_groups gr on gr.id=g.group_id where l.token=p_token and (gr.history_reset_at is null or g.started_at>=gr.history_reset_at) and p.share_photo and p.photo is not null
$function$;
update public.poker_games set ended_at=clock_timestamp() where group_id='dc26b33c-2c3d-4ef6-81cc-bd55dd0d786e' and ended_at is null;
update public.poker_groups set history_reset_at=clock_timestamp() where id='dc26b33c-2c3d-4ef6-81cc-bd55dd0d786e';
notify pgrst,'reload schema';