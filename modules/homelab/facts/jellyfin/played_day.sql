-- Never played means: not in Jellyfin, which has been the player since December 2025.
with seen as (select ItemId as id from UserData where Played=1 or PlayCount>0 or PlaybackPositionTicks>0
  union select substr(i,1,8)||'-'||substr(i,9,4)||'-'||substr(i,13,4)||'-'||substr(i,17,4)||'-'||substr(i,21,12) from (select upper(ItemId) as i from ActivityLogs where Type='VideoPlayback' and ItemId is not null))
select date('now','localtime') as day, case when b.Type like '%.Movie' then 'film' else 'episode' end as kind, count(*) as items, sum(b.Size) as bytes, sum(s.id is null) as unplayed_items, coalesce(sum(case when s.id is null then b.Size end),0) as unplayed_bytes
from BaseItems b left join seen s on s.id=b.Id where (b.Type like '%.Movie' or b.Type like '%.Episode') and b.IsVirtualItem=0 group by 2
