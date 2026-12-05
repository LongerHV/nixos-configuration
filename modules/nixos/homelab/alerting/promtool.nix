# Helpers to unit-test Prometheus alert rules with promtool at build time.
{ pkgs }:

{
  # One promtool test case: input series, the alert checked at evalTime,
  # and the labels + summary of every alert expected to fire (empty = must not fire).
  case = { series, alertname, evalTime, expected ? [ ] }: {
    interval = "1m";
    input_series = map (s: { series = s.name; inherit (s) values; }) series;
    alert_rule_test = [{
      eval_time = evalTime;
      inherit alertname;
      exp_alerts = map
        (e: {
          exp_labels = builtins.removeAttrs e [ "summary" ];
          exp_annotations = { inherit (e) summary; };
        })
        expected;
    }];
  };

  # Derivation that fails the build unless every case passes against rulesFile
  ruleCheck = name: rulesFile: tests: pkgs.runCommand "${name}-rules-test"
    { nativeBuildInputs = [ pkgs.prometheus.cli ]; } ''
    promtool test rules ${pkgs.writeText "${name}-rules-test.json" (builtins.toJSON {
      rule_files = [ "${rulesFile}" ];
      evaluation_interval = "1m";
      inherit tests;
    })}
    touch $out
  '';
}
