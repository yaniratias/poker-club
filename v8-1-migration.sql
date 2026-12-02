alter table public.poker_payment_links drop constraint poker_payment_links_url_check;
alter table public.poker_payment_links add column method text not null default 'paybox' check(method in ('paybox','bit'));
alter table public.poker_payment_links add constraint poker_payment_links_url_check check(length(url)<=2000 and ((method='paybox' and url ~ '^https://([A-Za-z0-9-]+[.])*(payboxapp[.]com|paybox[.]co[.]il)(/|$)') or (method='bit' and url ~ '^https://(([A-Za-z0-9-]+[.])*bitpay[.]co[.]il|public[.]bankhapoalim[.]co[.]il)(/|$)')));
create table public.poker_payment_notes(
 game_id uuid primary key references public.poker_games(id), group_id uuid not null references public.poker_groups(id),
 method text not null check(method in ('cash','paybox','bit')), link_id uuid references public.poker_payment_links(id) on delete set null,
 note text not null default '' check(length(note)<=500),
 check(method<>'cash' or link_id is null)
);
alter table public.poker_payment_notes enable row level security;
revoke all on public.poker_payment_notes from public,anon,authenticated;
grant select,insert,update,delete on public.poker_payment_notes to authenticated;
create policy owner_payment_notes on public.poker_payment_notes for all to authenticated using(poker_private.access_role(group_id)='owner') with check(poker_private.access_role(group_id)='owner' and exists(select 1 from public.poker_games g where g.id=game_id and g.group_id=poker_payment_notes.group_id) and (link_id is null or exists(select 1 from public.poker_payment_links l where l.id=link_id and l.group_id=poker_payment_notes.group_id and l.method=poker_payment_notes.method)));
notify pgrst,'reload schema';