{{ $items := .JSON.Array `data.open.nodes.#(url!="")#` }}
{{ $drafts := .JSON.Int "data.drafts.issueCount" }}
{{ $shown := 0 }}
{{/* Three groups: approved, broken, the rest. Broken wins, as an approval doesn't help a red one. */}}
{{ range $group := 3 }}
  {{ $inGroup := 0 }}
  {{ range $items }}
    {{ $ci := .String "commits.nodes.0.commit.statusCheckRollup.state" }}
    {{ $red := or (eq $ci "FAILURE") (eq $ci "ERROR") }}
    {{ $conflicts := eq (.String "mergeable") "CONFLICTING" }}
    {{ $approved := .Exists `latestOpinionatedReviews.nodes.#(state=="APPROVED")` }}
    {{/* Once that reviewer is asked again, it is their turn. */}}
    {{ $changes := false }}
    {{ $requests := .Array "reviewRequests.nodes" }}
    {{ range .Array `latestOpinionatedReviews.nodes.#(state=="CHANGES_REQUESTED")#` }}
      {{ $login := .String "author.login" }}
      {{ $asked := false }}
      {{ range $requests }}{{ if eq (.String "requestedReviewer.login") $login }}{{ $asked = true }}{{ end }}{{ end }}
      {{ if not $asked }}{{ $changes = true }}{{ end }}
    {{ end }}
    {{ $is := 2 }}
    {{ if or $red $conflicts $changes }}{{ $is = 1 }}{{ else if $approved }}{{ $is = 0 }}{{ end }}
    {{ if eq $is $group }}
      {{ if eq $inGroup 0 }}
        <div class="size-h6 color-subdue" style="text-transform: uppercase; letter-spacing: 0.05em; margin-bottom: 8px;{{ if gt $shown 0 }} margin-top: 15px;{{ end }}">{{ if eq $group 0 }}Approved{{ else if eq $group 1 }}Needs a fix{{ else }}Open{{ end }}</div>
        <ul class="list list-gap-10 collapsible-container" data-collapse-after="5">
      {{ end }}
      {{ $inGroup = add $inGroup 1 }}
      {{ $shown = add $shown 1 }}
      {{ $url := .String "url" }}
      {{ $reviewers := .Int "reviewRequests.totalCount" }}
      <li>
        <a href="{{ $url }}" class="color-highlight" style="display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; line-height: 1.3;">{{ .String "title" }}</a>
        <div style="font-size: 0.85em; margin-top: 2px;" class="color-subdue">
          {{ if $red }}<a href="{{ $url }}/checks" class="color-negative">CI failed</a> · {{ end }}
          {{ if $conflicts }}<span class="color-negative">conflicts</span> · {{ end }}
          {{ if $changes }}<span class="color-negative">changes requested</span> · {{ end }}
          <a href="{{ .String "repository.url" }}" class="color-subdue">{{ .String "repository.name" }}</a> #{{ .Int "number" }}
          · <span {{ .String "updatedAt" | parseTime "rfc3339" | toRelativeTime }}></span>
          {{ if or (eq $ci "PENDING") (eq $ci "EXPECTED") }}· CI running{{ end }}
          {{ if gt $reviewers 0 }}· waiting on {{ $reviewers }} reviewer{{ if ne $reviewers 1 }}s{{ end }}{{ end }}
        </div>
      </li>
    {{ end }}
  {{ end }}
  {{ if gt $inGroup 0 }}</ul>{{ end }}
{{ end }}
{{ if eq $shown 0 }}
  <p class="color-subdue" style="text-align: center;">No open pull requests</p>
{{ end }}
{{ if gt $drafts 0 }}
  <p class="size-h6 margin-top-10"><a href="https://github.com/pulls?q=is%3Apr+is%3Aopen+archived%3Afalse+author%3A%40me+-user%3A%40me+draft%3Atrue" class="color-subdue">{{ $drafts }} draft{{ if ne $drafts 1 }}s{{ end }}</a></p>
{{ end }}
