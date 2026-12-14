# The Matrix receiver always answers Alertmanager with 200, so failed sends never
# show up in alertmanager_notifications_failed_total. Each Prometheus scrapes its
# local receiver (job matrix-receiver); critical so it reaches ntfy instead.
#
# One rule per counter: increase() drops the metric name, so a single
# {__name__=~...} selector makes the three counters collide ("vector cannot
# contain metrics with the same labelset"). The rules share name and labels, so
# Alertmanager sees one alert.
map
  (kind: {
    alert = "MatrixDeliveryFailing";
    expr = ''
      sum by (job, host, instance) (
        increase(matrix_alertmanager_receiver_${kind}_failure_total[15m])
      ) > 0'';
    labels.severity = "critical";
    annotations.summary = "Alerts are not reaching Matrix (receiver on {{ $labels.host }})";
  })
  [ "send" "join_room" "templating" ]
