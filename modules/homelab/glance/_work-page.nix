{templates}: let
  # One GraphQL call per widget; statusCheckRollup includes Actions check runs, which REST /status omits.
  githubQuery = query: {
    type = "custom-api";
    # Short, so a finished review leaves the list.
    cache = "2m";
    url = "https://api.github.com/graphql";
    headers.Authorization = "Bearer \${GITHUB_TOKEN}";
    body.query = query;
  };
  linearQuery = query: {
    type = "custom-api";
    cache = "5m";
    url = "https://api.linear.app/graphql";
    # Personal API keys go in raw; Linear rejects them with a Bearer prefix.
    headers.Authorization = "\${LINEAR_API_KEY}";
    body.query = query;
  };
in {
  name = "Work";
  columns = [
    {
      size = "small";
      widgets = [
        {
          type = "clock";
          title = "Clock";
          timezone = "Europe/Copenhagen";
        }
        {
          type = "weather";
          title = "Weather";
          location = "\${WEATHER_LOCATION}";
          units = "metric";
          hour-format = "24h";
        }
        (linearQuery ''
            {
              # Review requests have their own widget on this page.
              notifications(first: 50, filter: {type: {nin: ["pullRequestReviewRequested", "pullRequestReviewRerequested"]}}) {
                nodes {
                  title subtitle inboxUrl createdAt readAt snoozedUntilAt actor { displayName }
                  ... on IssueNotification { issueId }
                  ... on PullRequestNotification { pullRequestId }
                  ... on ProjectNotification { projectId }
                  ... on DocumentNotification { documentId }
                  ... on InitiativeNotification { initiativeId }
                }
              }
            }
          ''
          // {
            title = "Inbox";
            title-url = "https://linear.app/inbox";
            cache = "2m";
            template = templates.linear-notifications;
          })
        {
          type = "calendar";
          first-day-of-week = "monday";
        }
      ];
    }
    {
      size = "full";
      widgets = [
        {
          type = "bookmarks";
          title = "Applications";
          groups = [
            {
              title = "Communication";
              links = [
                {
                  title = "Outlook";
                  url = "https://outlook.office.com";
                  icon = "si:microsoftoutlook";
                  same-tab = true;
                }
                {
                  title = "Teams";
                  url = "https://teams.microsoft.com";
                  icon = "si:microsoftteams";
                  same-tab = true;
                }
                {
                  title = "Slack";
                  url = "https://slack.com";
                  icon = "si:slack";
                  same-tab = true;
                }
                {
                  title = "Linear";
                  url = "https://linear.app";
                  icon = "si:linear";
                  same-tab = true;
                }
              ];
            }
            {
              title = "Infra";
              links = [
                {
                  title = "Grafana";
                  url = "\${URL_GRAFANA}";
                  icon = "si:grafana";
                  same-tab = true;
                }
                {
                  title = "Scaleway";
                  url = "https://console.scaleway.com";
                  icon = "si:scaleway";
                  same-tab = true;
                }
                {
                  title = "Growthbook";
                  url = "https://app.growthbook.io";
                  icon = "mdi:ab-testing";
                  same-tab = true;
                }
                {
                  title = "Metabase";
                  url = "\${URL_METABASE}";
                  icon = "si:metabase";
                  same-tab = true;
                }
                {
                  title = "Dagster";
                  url = "https://ao.eu.dagster.cloud";
                  icon = "mdi:format-list-checks";
                  same-tab = true;
                }
              ];
            }
            {
              title = "Development";
              links = [
                {
                  title = "Copilot";
                  url = "https://github.com/copilot";
                  icon = "si:githubcopilot";
                  same-tab = true;
                }
                {
                  title = "ArgoCD";
                  url = "\${URL_ARGOCD}";
                  icon = "si:argo";
                  same-tab = true;
                }
                {
                  title = "ArgoCD (Dev)";
                  url = "\${URL_ARGOCD_DEV}";
                  icon = "si:argo";
                  same-tab = true;
                }
              ];
            }
          ];
        }
        {
          type = "group";
          widgets = [
            (linearQuery ''
                {
                  viewer {
                    assignedIssues(first: 25, orderBy: updatedAt, filter: {state: {type: {in: ["unstarted", "started"]}}}) {
                      nodes { identifier title url priority priorityLabel updatedAt state { name type color position } creator { displayName isMe } team { id key name } }
                    }
                  }
                  projects(first: 15, orderBy: updatedAt, filter: {
                    status: {type: {in: ["started", "planned"]}}
                    or: [{lead: {isMe: {eq: true}}}, {members: {some: {isMe: {eq: true}}}}]
                  }) {
                    nodes { name url progress health priority priorityLabel targetDate status { name type color } lead { displayName } }
                  }
                }
              ''
              // {
                title = "Linear";
                title-url = "https://linear.app";
                css-class = "linear-overview";
                template = templates.linear-overview;
              })
            {
              type = "hacker-news";
              collapse-after = 10;
            }
            {
              type = "rss";
              cache = "15m";
              collapse-after = 10;
              title-url = "https://www.inoreader.com/all_articles";
              feeds = [
                {
                  title = "Inoreader";
                  url = "https://www.inoreader.com/stream/user/1004648594/tag/all-articles";
                }
              ];
            }
          ];
        }
      ];
    }
    {
      size = "small";
      widgets = [
        {
          type = "custom-api";
          title = "Recent Repos";
          title-url = "https://github.com";
          cache = "10m";
          url = "https://api.github.com/user/repos?sort=pushed&per_page=15&affiliation=owner,collaborator,organization_member";
          headers = {
            Authorization = "Bearer \${GITHUB_TOKEN}";
            Accept = "application/vnd.github.v3+json";
          };
          template = templates.recent-repos;
        }
        (githubQuery ''
            {
              search(query: "is:pr is:open archived:false review-requested:@me sort:created-asc", type: ISSUE, first: 30) {
                nodes {
                  ... on PullRequest {
                    title url number isDraft mergeable createdAt additions deletions changedFiles
                    author { login avatarUrl(size: 32) }
                    repository { name url }
                    viewerLatestReview { state }
                    timelineItems(itemTypes: REVIEW_REQUESTED_EVENT, last: 30) {
                      nodes { ... on ReviewRequestedEvent { createdAt requestedReviewer { ... on User { isViewer } } } }
                    }
                    commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
                  }
                }
              }
            }
          ''
          // {
            title = "PRs Awaiting Review";
            title-url = "https://github.com/pulls/review-requested";
            template = templates.prs-awaiting-review;
          })
        (githubQuery ''
            {
              open: search(query: "is:pr is:open archived:false author:@me -user:@me draft:false sort:updated-desc", type: ISSUE, first: 50) {
                nodes {
                  ... on PullRequest {
                    title url number mergeable updatedAt
                    repository { name url }
                    reviewRequests(first: 20) { totalCount nodes { requestedReviewer { ... on User { login } } } }
                    # reviewDecision is empty where the repository doesn't require a review.
                    latestOpinionatedReviews(first: 20) { nodes { state author { login } } }
                    commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
                  }
                }
              }
              drafts: search(query: "is:pr is:open archived:false author:@me -user:@me draft:true", type: ISSUE) { issueCount }
            }
          ''
          // {
            title = "My Pull Requests";
            title-url = "https://github.com/pulls";
            template = templates.my-pull-requests;
          })
      ];
    }
  ];
}
