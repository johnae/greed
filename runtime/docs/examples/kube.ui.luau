-- ui block: title="kube" where="pane"
state({ res = "pods", ns = "all", filter = "", kind = "", rns = "", rname = "", follow = true, wrap = false, ts = false, lfilter = "", sort = "", names = {} })

local info = Data({ id = "info", command = [==[kubectl config view --minify -o json | jq --arg v "$(kubectl version -o json 2>/dev/null | jq -r .serverVersion.gitVersion)" '[{context: ."current-context", cluster: .clusters[0].name, user: .users[0].name, version: $v}]']==] })
local nslist = Data({ id = "nslist", every = "30s", command = [==[kubectl get namespaces -o json | jq '[.items[] | {NAME: .metadata.name}]']==] })

-- What the keys act on: the row under the cursor.
local function on_row(row)
  state.kind, state.rns, state.rname = row.kind, row.NAMESPACE or "", row.NAME
end

Key({ bind = "0", label = "all", on = function() state.ns = "all" end })
Key({ bind = "1", label = "default", on = function() state.ns = "default" end })
Key({ bind = "n", label = "namespace", on = function() ask("ns", "namespace", nslist.NAME) end })
Key({ bind = ":", label = "resource", on = function()
  if ask("res", "resource", { "pods", "deploy: deployments", "svc: services", "nodes" }) then
    state.filter, state.sort = "", ""
    unmark()
  end
end })
Key({ bind = "/", label = "filter", on = function() ask("filter", "filter") end })
Key({ bind = "esc", hidden = true, on = function() state.filter = ""; unmark() end })
Key({ bind = "d", label = "describe", on = function(row) on_row(row); push("describe") end })
Key({ bind = "y", label = "yaml", on = function(row) on_row(row); push("yaml") end })
Key({ bind = "e", label = "edit", on = function(row) on_row(row); edit("edit") end })
Key({ bind = "m", label = "mark", on = function(row) mark() end })
Key({ bind = "ctrl-d", label = "delete", on = function(row, rows)
  on_row(rows[1])
  state.names = rows.NAME
  run("delete")
end })
Key({ bind = "ctrl-r", label = "reload", on = function() refresh() end })
for key, column in { N = "NAME", A = "AGE", S = "STATUS", R = "RESTARTS" } do
  Key({ bind = key, label = `by {string.lower(column)}`, on = function() sort("sort", column) end })
end

Run({ id = "delete", where = "quiet", confirm = `Delete {#state.names} {state.kind}?`,
  command = "kubectl delete @kind @names $(test -n @rns && echo --namespace=@rns) --wait=false" })
Edit({ id = "edit", of = "kubectl get @kind @rname $(test -n @rns && echo --namespace=@rns) -o yaml", language = "yaml",
  title = `{state.kind}/{state.rname}`, command = "kubectl apply -f -" })
Run({ id = "shell", title = "shell", command = "kubectl exec -it --namespace=@rns @rname -- sh -c 'command -v bash >/dev/null && exec bash || exec sh'" })

local function to_logs(row)
  on_row(row)
  push("logs")
end

-- Each resource: its command, columns, the tone of a row, what enter does.
local kinds = {
  pods = {
    title = "Pods",
    columns = "NAMESPACE,NAME,READY,STATUS,RESTARTS,IP,NODE,AGE",
    command = [==[kubectl get pods $(test @ns = all && echo -A || echo --namespace=@ns) -o json | jq 'def age: fromdate | now - . | if . < 120 then "\(floor)s" elif . < 7200 then "\(./60|floor)m" elif . < 172800 then "\(./3600|floor)h" else "\(./86400|floor)d" end; [.items[] | {kind: "pod", NAMESPACE: .metadata.namespace, NAME: .metadata.name, READY: "\([.status.containerStatuses[]? | select(.ready)] | length)/\(.spec.containers | length)", STATUS: (if .metadata.deletionTimestamp then "Terminating" else ([.status.containerStatuses[]? | .state.waiting.reason // .state.terminated.reason // empty] | first) // .status.reason // .status.phase end), RESTARTS: ([.status.containerStatuses[]?.restartCount] | add // 0), IP: (.status.podIP // "n/a"), NODE: (.spec.nodeName // "n/a"), AGE: (.metadata.creationTimestamp | age)}]']==],
    tone = function(row)
      if row.STATUS == "Running" then
        return if row.READY == "0/1" then "warn" else ""
      elseif row.STATUS == "Completed" or row.STATUS == "Succeeded" then
        return "dim"
      end
      return if row.STATUS == "Pending" or row.STATUS == "Terminating" then "warn" else "bad"
    end,
    open = to_logs,
  },
  deploy = {
    title = "Deployments",
    columns = "NAMESPACE,NAME,READY,UP-TO-DATE,AVAILABLE,AGE",
    command = [==[kubectl get deployments $(test @ns = all && echo -A || echo --namespace=@ns) -o json | jq 'def age: fromdate | now - . | if . < 120 then "\(floor)s" elif . < 7200 then "\(./60|floor)m" elif . < 172800 then "\(./3600|floor)h" else "\(./86400|floor)d" end; [.items[] | {kind: "deployment", NAMESPACE: .metadata.namespace, NAME: .metadata.name, READY: "\(.status.readyReplicas // 0)/\(.spec.replicas // 0)", "UP-TO-DATE": (.status.updatedReplicas // 0), AVAILABLE: (.status.availableReplicas // 0), AGE: (.metadata.creationTimestamp | age), ok: ((.status.readyReplicas // 0) == (.spec.replicas // 0))}]']==],
    tone = function(row) return if row.ok then "" else "warn" end,
    open = function(row) state.filter = row.NAME; state.res = "pods" end,
  },
  svc = {
    title = "Services",
    columns = "NAMESPACE,NAME,TYPE,CLUSTER-IP,EXTERNAL-IP,PORTS,AGE",
    command = [==[kubectl get services $(test @ns = all && echo -A || echo --namespace=@ns) -o json | jq 'def age: fromdate | now - . | if . < 120 then "\(floor)s" elif . < 7200 then "\(./60|floor)m" elif . < 172800 then "\(./3600|floor)h" else "\(./86400|floor)d" end; [.items[] | {kind: "service", NAMESPACE: .metadata.namespace, NAME: .metadata.name, TYPE: .spec.type, "CLUSTER-IP": (.spec.clusterIP // ""), "EXTERNAL-IP": ([.status.loadBalancer.ingress[]? | .ip // .hostname] | join(",")), PORTS: ([.spec.ports[]? | "\(.port)/\(.protocol)"] | join(" ")), AGE: (.metadata.creationTimestamp | age)}]']==],
  },
  nodes = {
    title = "Nodes",
    columns = "NAME,STATUS,ROLES,VERSION,INTERNAL-IP,AGE",
    command = [==[kubectl get nodes -o json | jq 'def age: fromdate | now - . | if . < 120 then "\(floor)s" elif . < 7200 then "\(./60|floor)m" elif . < 172800 then "\(./3600|floor)h" else "\(./86400|floor)d" end; [.items[] | {kind: "node", NAME: .metadata.name, STATUS: ([.status.conditions[] | select(.type == "Ready") | if .status == "True" then "Ready" else "NotReady" end] | first), ROLES: ([.metadata.labels | keys[] | select(startswith("node-role.kubernetes.io/")) | sub("node-role.kubernetes.io/"; "")] | join(",")), VERSION: .status.nodeInfo.kubeletVersion, "INTERNAL-IP": ([.status.addresses[] | select(.type == "InternalIP") | .address] | first), AGE: (.metadata.creationTimestamp | age)}]']==],
    tone = function(row) return if row.STATUS == "Ready" then "" else "bad" end,
  },
}
local kind = kinds[state.res] or kinds.pods
if kind == kinds.pods then
  Key({ bind = "l", label = "logs", on = function(row) to_logs(row) end })
  Key({ bind = "s", label = "shell", on = function(row) on_row(row); run("shell") end })
end
local rows = Data({ id = "rows_" .. kind.title, every = "5s", command = kind.command })
local filtered = if state.filter == "" then "" else `</{state.filter}> `

Page({ id = "logs",
  Key({ bind = "f", label = "follow", on = function() state.follow = not state.follow end }),
  Key({ bind = "w", label = "wrap", on = function() state.wrap = not state.wrap end }),
  Key({ bind = "t", label = "timestamps", on = function() state.ts = not state.ts end }),
  Key({ bind = "/", label = "filter", on = function() ask("lfilter", "filter") end }),
  Box({ title = ` Logs {state.rns}/{state.rname} `,
    Output({ id = "logs", follow = state.follow, wrap = state.wrap, filter = state.lfilter,
      command = "kubectl logs -f --tail=500 --all-containers --prefix --namespace=@rns @rname $(test @ts = true && echo --timestamps)" }),
  }),
})
Page({ id = "describe",
  Box({ title = ` Describe {state.kind} {state.rname} `,
    Output({ id = "describe", wrap = true, command = "kubectl describe @kind @rname $(test -n @rns && echo --namespace=@rns)" }),
  }),
})
Page({ id = "yaml",
  Box({ title = ` YAML {state.kind} {state.rname} `,
    Output({ id = "yaml", language = "yaml", command = "kubectl get @kind @rname $(test -n @rns && echo --namespace=@rns) -o yaml" }),
  }),
})

local function detail(label, value)
  return Line({ Span({ label, tone = "accent" }), tostring(value) })
end

return {
  Row({ gap = 6, fit = true, always = true,
    Column({
      detail("Context: ", info.context[1]),
      detail("Cluster: ", info.cluster[1]),
      detail("User:    ", info.user[1]),
      detail("K8s Rev: ", info.version[1]),
    }),
    Keys({ columns = 3 }),
  }),
  Box({ title = ` {kind.title}({state.ns})[{#rows}] {filtered}`,
    Table({ of = rows, plain = true, key = "NAMESPACE,NAME", filter = state.filter, sort = state.sort,
      columns = kind.columns, tone = kind.tone, open = kind.open }),
  }),
}
