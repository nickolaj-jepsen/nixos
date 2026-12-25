-- What the library is made of today. load.sh turns this into Radarr's variant.
select date('now','localtime') as day, 'sonarr' as app,
  case when Title like '%2160p%' then '2160p' when Title like '%1080p%' then '1080p' when Title like '%720p%' then '720p' when Title like 'Unknown%' then 'unknown' else 'SD' end as resolution,
  case when c in ('x264','h264','avc') then 'H.264' when c in ('x265','h265','hevc') then 'H.265' when c='av1' then 'AV1' when c is null or c='' then 'unknown' else 'older' end as codec,
  count(*) as files, sum(f.Size) as bytes
from (select Size, json_extract(Quality,'$.quality') as q, lower(json_extract(MediaInfo,'$.videoFormat')) as c from EpisodeFiles) f left join QualityDefinitions d on d.Quality=f.q
group by 3,4
