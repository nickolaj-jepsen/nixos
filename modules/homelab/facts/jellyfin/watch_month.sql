-- A start is paired with the next stop of the same account and item, and capped at the item's length (an
-- hour when it is gone): a player left on pause once turned 7 hours into 183.
with ev as (select Id, UserId, upper(ItemId) as i, DateCreated, julianday(DateCreated) as at, Type from ActivityLogs where Type in ('VideoPlayback','VideoPlaybackStopped') and ItemId is not null),
n as (select *, lead(Type) over w as next_type, lead(at) over w as next_at from ev window w as (partition by UserId, i order by at, Id)),
p as (select strftime('%Y-%m-01', n.DateCreated, 'localtime') as month, date(n.DateCreated,'localtime') as d,
    case when b.Type like '%.Movie' then 'film' when b.Type like '%.Episode' then 'episode' else 'gone' end as kind,
    case when next_type='VideoPlaybackStopped' then min((next_at-at)*24, coalesce(b.RunTimeTicks/36000000000.0, 1.0)) end as hours
  from n left join BaseItems b on b.Id = substr(i,1,8)||'-'||substr(i,9,4)||'-'||substr(i,13,4)||'-'||substr(i,17,4)||'-'||substr(i,21,12)
  where n.Type='VideoPlayback')
select month, kind, count(*) as plays, count(hours) as plays_timed, round(coalesce(sum(hours),0),2) as hours, count(distinct d) as days_watched from p group by 1,2
