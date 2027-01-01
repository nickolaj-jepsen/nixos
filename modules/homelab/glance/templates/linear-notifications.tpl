{{/* One row per title: its newest waiting notification, and how many more there are.
The API can't filter on readAt, so unread and unsnoozed are picked out here. */}}
{{ $all := .JSON.Array "data.notifications.nodes" }}
{{ $rows := 0 }}
<ul class="list list-gap-10 collapsible-container" data-collapse-after="5">
  {{ range unique "title" $all }}
    {{ $title := .String "title" }}
    {{ $newest := . }}
    {{ $waiting := 0 }}
    {{ range $all }}
      {{ $snoozed := false }}
      {{ with .String "snoozedUntilAt" }}{{ $snoozed = (parseTime "rfc3339" .).After now }}{{ end }}
      {{ if and (eq (.String "title") $title) (eq (.String "readAt") "") (not $snoozed) }}
        {{ if eq $waiting 0 }}{{ $newest = . }}{{ end }}
        {{ $waiting = add $waiting 1 }}
      {{ end }}
    {{ end }}
    {{ if gt $waiting 0 }}
      {{ $rows = add $rows 1 }}
      <li>
        <a href="{{ $newest.String "inboxUrl" }}" class="color-highlight" style="display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; line-height: 1.3;">{{ $title }}</a>
        <div style="font-size: 0.85em; margin-top: 2px; display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden;" class="color-subdue">
          {{ with $newest.String "actor.displayName" }}{{ . }} · {{ end }}<span {{ $newest.String "createdAt" | parseTime "rfc3339" | toRelativeTime }}></span>{{ if gt $waiting 1 }} · {{ sub $waiting 1 }} more{{ end }}
          {{ with $newest.String "subtitle" }}<br>{{ . }}{{ end }}
        </div>
      </li>
    {{ end }}
  {{ end }}
</ul>
{{ if eq $rows 0 }}
  <p class="color-subdue" style="text-align: center;">Inbox zero</p>
{{ end }}
