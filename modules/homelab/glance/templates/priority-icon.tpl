{{/* Linear-style priority glyph for any node with priority + priorityLabel. */}}
{{ define "priority-icon" }}
  {{ $p := .Int "priority" }}
  <svg viewBox="0 0 16 16" width="14" height="14" style="flex-shrink: 0; margin-top: 0.2em;" aria-label="{{ .String "priorityLabel" }}"><title>{{ .String "priorityLabel" }}</title>
    {{ if eq $p 1 }}
      <rect x="1" y="1" width="14" height="14" rx="3" fill="var(--color-negative)"/><rect x="7" y="3.5" width="2" height="6" rx="1" fill="var(--color-widget-background)"/><rect x="7" y="10.75" width="2" height="2" rx="1" fill="var(--color-widget-background)"/>
    {{ else if eq $p 0 }}
      <g fill="currentColor" opacity="0.4"><rect x="1.5" y="7.25" width="3" height="1.5" rx="0.75"/><rect x="6.5" y="7.25" width="3" height="1.5" rx="0.75"/><rect x="11.5" y="7.25" width="3" height="1.5" rx="0.75"/></g>
    {{ else }}
      <g fill="currentColor"><rect x="1.5" y="8" width="3" height="6" rx="1"/><rect x="6.5" y="5" width="3" height="9" rx="1"{{ if gt $p 3 }} opacity="0.3"{{ end }}/><rect x="11.5" y="2" width="3" height="12" rx="1"{{ if gt $p 2 }} opacity="0.3"{{ end }}/></g>
    {{ end }}
  </svg>
{{ end }}
