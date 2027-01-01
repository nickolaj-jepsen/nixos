{{/* When you were last asked. Empty if only a team was asked, which sorts first. */}}
{{ $asked := "timelineItems.nodes.#(requestedReviewer.isViewer==true)#|@reverse|0.createdAt" }}
{{ $items := sortByString $asked "asc" (.JSON.Array `data.search.nodes.#(url!="")#`) }}
{{ $drafts := 0 }}
{{ range $items }}{{ if .Bool "isDraft" }}{{ $drafts = add $drafts 1 }}{{ end }}{{ end }}
{{ if eq (len $items) $drafts }}
  <p class="color-subdue" style="text-align: center;">No PRs awaiting review 🎉</p>
{{ else }}
  <ul class="list list-gap-14 collapsible-container" data-collapse-after="6">
    {{/* Reviewed before and asked again first: someone can't go on without you. */}}
    {{ range $pass := 2 }}
      {{ range $items }}
        {{/* PENDING is a review you started and have not sent. */}}
        {{ $review := .String "viewerLatestReview.state" }}
        {{ $again := not (or (eq $review "") (eq $review "PENDING")) }}
        {{ if and (not (.Bool "isDraft")) (eq $again (eq $pass 0)) }}
          {{ $url := .String "url" }}
          {{ $ci := .String "commits.nodes.0.commit.statusCheckRollup.state" }}
          <li><div style="display: flex; gap: 8px; align-items: flex-start;">
            {{ $avatar := .String "author.avatarUrl" }}
            {{ with .String "author.login" }}<a href="https://github.com/{{ . }}" title="{{ . }}" style="flex-shrink: 0;"><img src="{{ $avatar }}" alt="{{ . }}" style="width: 24px; height: 24px; border-radius: 50%;" /></a>{{ end }}
            <div style="min-width: 0; flex: 1;">
              <a href="{{ $url }}" class="color-highlight" style="display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; line-height: 1.3;">{{ .String "title" }}</a>
              <div style="font-size: 0.85em; margin-top: 2px;" class="color-subdue">
                {{ if $again }}<span class="color-primary">Re-review</span>{{ else }}New{{ end }}
                · {{ with .String $asked }}asked <span {{ parseTime "rfc3339" . | toRelativeTime }}></span>{{ else }}opened <span {{ .String "createdAt" | parseTime "rfc3339" | toRelativeTime }}></span>{{ end }} ago
                <br><a href="{{ .String "repository.url" }}" class="color-subdue">{{ .String "repository.name" }}</a> #{{ .Int "number" }} · {{ .Int "changedFiles" }} file{{ if ne (.Int "changedFiles") 1 }}s{{ end }}, +{{ .Int "additions" }} −{{ .Int "deletions" }}
                {{ if or (eq $ci "FAILURE") (eq $ci "ERROR") }}· <a href="{{ $url }}/checks" class="color-negative">CI failed</a>{{ else if or (eq $ci "PENDING") (eq $ci "EXPECTED") }}· CI running{{ end }}
                {{ if eq (.String "mergeable") "CONFLICTING" }}· <span class="color-negative">conflicts</span>{{ end }}
              </div>
            </div>
          </div></li>
        {{ end }}
      {{ end }}
    {{ end }}
  </ul>
{{ end }}
{{ if gt $drafts 0 }}
  <p class="size-h6 margin-top-10"><a href="https://github.com/pulls?q=is%3Apr+is%3Aopen+archived%3Afalse+review-requested%3A%40me+draft%3Atrue" class="color-subdue">{{ $drafts }} draft{{ if ne $drafts 1 }}s{{ end }}</a></p>
{{ end }}
