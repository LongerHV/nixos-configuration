# The Matrix receiver always answers Alertmanager with 200, so failed sends never
# show up in alertmanager_notifications_failed_total. Each Prometheus scrapes its
# local receiver (job matrix-receiver); critical so it reaches ntfy instead.
{
  alert = "MatrixDeliveryFailing";
  expr = ''
    sum by (job, host, instance) (
      increase({__name__=~"matrix_alertmanager_receiver_(send|join_room|templating)_failure_total"}[15m])
    ) > 0'';
  labels.severity = "critical";
  annotations.summary = "Alerts are not reaching Matrix (receiver on {{ $labels.host }})";
}
