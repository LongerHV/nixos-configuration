# Turns ot-ctl output into Prometheus text format for node_exporter's textfile
# collector. Input is several ot-ctl commands, each preceded by "### <command>".

function snake(s) {
  s = gensub(/([a-z0-9])([A-Z])/, "\\1_\\2", "g", s)
  gsub(/ +/, "_", s)
  return tolower(s)
}

function trim(s) {
  gsub(/^ +| +$/, "", s)
  return s
}

function sample(name, labels, value) {
  if (!(name in buf)) order[++n] = name
  buf[name] = buf[name] name (labels == "" ? "" : "{" labels "}") " " value "\n"
}

# Columns of a "| a | b |" table row, trimmed, into cols[1..]
function columns(line, cols,    parts, i, k) {
  k = split(line, parts, "|")
  for (i = 2; i < k; i++) cols[i - 1] = trim(parts[i])
  return k - 2
}

BEGIN {
  help["otbr_scrape_success"] = "1 if ot-ctl answered"
  help["otbr_role"] = "Thread role of this border router"
  help["otbr_partition_id"] = "Thread partition ID, only while attached; differing values across border routers mean a split network"
  help["otbr_leader_router_id"] = "Router ID of the partition leader"
  help["otbr_network_data_version"] = "Network data version"
  help["otbr_routers"] = "Routers in the router table"
  help["otbr_children"] = "Children attached to this border router"
  help["otbr_neighbor_rssi_average_dbm"] = "Average RSSI of frames from a neighbor"
  help["otbr_neighbor_rssi_last_dbm"] = "RSSI of the last frame from a neighbor"
  help["otbr_neighbor_age_seconds"] = "Seconds since a neighbor was last heard"
  help["otbr_router_link_quality_in"] = "Incoming link quality (0-3) to a neighboring router"
  help["otbr_router_link_quality_out"] = "Outgoing link quality (0-3) to a neighboring router"
  help["otbr_router_path_cost"] = "Path cost to a router"
  help["otbr_mac_frames_total"] = "MAC layer frame counters"
  help["otbr_mle_events_total"] = "MLE counters (role changes, attach attempts, partition ID changes)"
  split("otbr_mac_frames_total otbr_mle_events_total", counters, " ")
  for (i in counters) type[counters[i]] = "counter"
}

{ sub(/\r$/, "") }

/^### / { section = substr($0, 5); header = 1; next }
/^Done$/ || /^Error/ || /^$/ { next }

section == "state" {
  role = trim($0)
  next
}

section == "partitionid" { partition = trim($0); next }

section == "leaderdata" {
  if (split($0, kv, ": ") == 2) {
    if (kv[1] == "Leader Router ID") sample("otbr_leader_router_id", "", kv[2])
    if (kv[1] == "Data Version") sample("otbr_network_data_version", "", kv[2])
  }
  next
}

section == "counters mac" || section == "counters mle" {
  if (split($0, kv, ": ") == 2) {
    metric = section == "counters mac" ? "otbr_mac_frames_total" : "otbr_mle_events_total"
    sample(metric, "name=\"" snake(trim(kv[1])) "\"", kv[2])
  }
  next
}

# Tables: a header row (the first row after "### "), a "+---" separator, then data rows
/^\+/ { next }
/^\|/ {
  ncols = columns($0, cols)
  if (header) {
    header = 0
    delete idx
    for (i = 1; i <= ncols; i++) idx[cols[i]] = i
    next
  }
  if (section == "child table") children++
  if (section == "router table") {
    routers++
    # Link 1 = a direct neighbor; link qualities are only meaningful then
    l = "router_id=\"" cols[idx["ID"]] "\",ext_mac=\"" cols[idx["Extended MAC"]] "\""
    sample("otbr_router_path_cost", l, cols[idx["Path Cost"]])
    if (cols[idx["Link"]] == "1") {
      sample("otbr_router_link_quality_in", l, cols[idx["LQ In"]])
      sample("otbr_router_link_quality_out", l, cols[idx["LQ Out"]])
    }
  }
  if (section == "neighbor table") {
    l = "role=\"" (cols[idx["Role"]] == "R" ? "router" : "child") "\",rloc16=\"" cols[idx["RLOC16"]] \
      "\",ext_mac=\"" cols[idx["Extended MAC"]] "\""
    sample("otbr_neighbor_rssi_average_dbm", l, cols[idx["Avg RSSI"]])
    sample("otbr_neighbor_rssi_last_dbm", l, cols[idx["Last RSSI"]])
    sample("otbr_neighbor_age_seconds", l, cols[idx["Age"]])
  }
  next
}

END {
  ok = role ~ /^(disabled|detached|child|router|leader)$/
  sample("otbr_scrape_success", "", ok ? 1 : 0)
  if (ok) {
    split("disabled detached child router leader", roles, " ")
    for (i = 1; i <= 5; i++) sample("otbr_role", "role=\"" roles[i] "\"", roles[i] == role ? 1 : 0)
    if (role ~ /^(child|router|leader)$/ && partition ~ /^[0-9]+$/) sample("otbr_partition_id", "", partition)
    sample("otbr_routers", "", routers + 0)
    sample("otbr_children", "", children + 0)
  }
  for (i = 1; i <= n; i++) {
    name = order[i]
    if (!ok && name != "otbr_scrape_success") continue
    if (name in help) print "# HELP " name " " help[name]
    print "# TYPE " name " " (name in type ? type[name] : "gauge")
    printf "%s", buf[name]
  }
}
