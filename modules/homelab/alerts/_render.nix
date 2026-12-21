# _rules.nix as the JSON Grafana's provisioning API takes for one rule group.
{lib}: let
  thresholds = import ./_thresholds.nix;
  rules = import ./_rules.nix {inherit thresholds;};

  folderUid = "dejsz81vi1eyob";
  group = "1m";

  query = {
    prometheus = {
      uid = "grafanacloud-prom";
      model = {
        editorMode = "code";
        instant = true;
        range = false;
        legendFormat = "__auto";
      };
      queryType = "";
    };
    loki = {
      uid = "grafanacloud-logs";
      model.queryType = "instant";
      queryType = "instant";
    };
  };
  common = {
    intervalMs = 1000;
    maxDataPoints = 43200;
  };

  render = title: rule: let
    type = rule.source or "prometheus";
    source = query.${type};
  in {
    inherit title;
    inherit (rule) uid;
    orgID = 1;
    folderUID = folderUid;
    ruleGroup = group;
    condition = "C";
    for = rule.for or "0s";
    keep_firing_for = "0s";
    noDataState = rule.noData or "OK";
    execErrState = rule.execErr or "Error";
    isPaused = false;
    labels = {inherit (rule) severity;};
    annotations = lib.filterAttrs (_: v: v != null) {
      inherit (rule) summary;
      description = rule.description or null;
    };
    data = [
      {
        refId = "A";
        inherit (source) queryType;
        datasourceUid = source.uid;
        relativeTimeRange = {
          from = rule.window or 600;
          to = 0;
        };
        model =
          common
          // source.model
          // {
            refId = "A";
            inherit (rule) expr;
            datasource = {
              inherit type;
              inherit (source) uid;
            };
          };
      }
      {
        refId = "C";
        queryType = "";
        datasourceUid = "__expr__";
        relativeTimeRange = {
          from = 0;
          to = 0;
        };
        model =
          common
          // {
            refId = "C";
            type = "threshold";
            expression = "A";
            datasource = {
              type = "__expr__";
              uid = "__expr__";
            };
            conditions = [
              {
                evaluator =
                  if rule ? below
                  then {
                    type = "lt";
                    params = [rule.below];
                  }
                  else {
                    type = "gt";
                    params = [(rule.above or 0)];
                  };
                operator.type = "and";
                query.params = ["C"];
                reducer.type = "last";
              }
            ];
          };
      }
    ];
  };
in {
  inherit folderUid;
  title = group;
  interval = 60;
  rules = lib.mapAttrsToList render rules;
}
