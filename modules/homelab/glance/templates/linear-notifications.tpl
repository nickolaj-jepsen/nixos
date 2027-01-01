{{/* One row per item: its newest waiting notification, and how many more there are.
The API can't filter on readAt, so unread and unsnoozed are picked out here. */}}
{{ $all := .JSON.Array "data.notifications.nodes" }}
{{/* Two pull requests can share a title, and some notifications have only a title. */}}
{{ $item := "[title,issueId,pullRequestId,projectId,documentId,initiativeId]" }}
{{ $rows := 0 }}
<ul class="list list-gap-10 collapsible-container" data-collapse-after="5">
  {{ range $i, $row := $all }}
    {{ $first := -1 }}
    {{ $waiting := 0 }}
    {{ range $j, $other := $all }}
      {{ if and (eq ($other.String $item) ($row.String $item)) (eq ($other.String "readAt") "") }}
        {{ $snoozed := false }}
        {{ with $other.String "snoozedUntilAt" }}{{ $snoozed = (parseTime "rfc3339" .).After now }}{{ end }}
        {{ if not $snoozed }}
          {{ if eq $waiting 0 }}{{ $first = $j }}{{ end }}
          {{ $waiting = add $waiting 1 }}
        {{ end }}
      {{ end }}
    {{ end }}
    {{ if eq $first $i }}
      {{ $rows = add $rows 1 }}
      <li>
        <a href="{{ .String "inboxUrl" }}" class="color-highlight" style="display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; line-height: 1.3;">{{ .String "title" }}</a>
        <div style="font-size: 0.85em; margin-top: 2px; display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden;" class="color-subdue">
          {{ with .String "actor.displayName" }}{{ . }} · {{ end }}<span {{ .String "createdAt" | parseTime "rfc3339" | toRelativeTime }}></span>{{ if gt $waiting 1 }} · {{ sub $waiting 1 }} more{{ end }}
          {{ with .String "subtitle" }}<br>{{ . }}{{ end }}
        </div>
      </li>
    {{ end }}
  {{ end }}
</ul>
{{ if eq $rows 0 }}
  <p class="color-subdue" style="text-align: center;">Inbox zero</p>
{{ end }}
