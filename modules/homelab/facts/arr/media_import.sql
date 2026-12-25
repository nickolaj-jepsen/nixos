-- One row per imported file; a double episode is one file. It replaced a worse copy when the same item
-- lost a file with the reason Upgrade in the ten minutes before. Not after: then this file is the one that
-- was lost, as when an episode arrives in two copies at once. Sizes are missing before 2024.
-- load.sh turns this into Radarr's variant: other names, and there 6 is the deletion.
with res(q, r) as (select Quality, case when Title like '%2160p%' then '2160p' when Title like '%1080p%' then '1080p' when Title like '%720p%' then '720p' when Title like 'Unknown%' then 'unknown' else 'SD' end from QualityDefinitions),
up as (select Id, EpisodeId as item, julianday(Date) as at, cast(json_extract(Data,'$.size') as integer) as old_bytes from History where EventType=5 and json_extract(Data,'$.reason')='Upgrade'),
imp as (select Id, EpisodeId as item, Date, julianday(Date) as at, coalesce(json_extract(Data,'$.fileId'), 'h'||Id) as file, cast(json_extract(Data,'$.size') as integer) as bytes, json_extract(Quality,'$.quality') as q from History where EventType=3),
hit as (select i.*, u.old_bytes, u.item is not null as is_up from imp i left join up u on u.item=i.item and u.Id < i.Id and abs(u.at-i.at) < 0.007)
select 'sonarr' as app, min(Id) as event_id, strftime('%Y-%m-%dT%H:00:00Z', min(Date)) as hour, case when max(is_up) then 'upgrade' else 'new' end as kind, coalesce((select r from res where res.q=hit.q),'unknown') as resolution, max(bytes) as bytes, max(old_bytes) as replaced_bytes
from hit group by file
