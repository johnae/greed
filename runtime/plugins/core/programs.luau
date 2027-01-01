-- Which commands of the programs people reach their systems with only look:
-- forges (gh, glab), issue trackers, clouds, clusters, a machine's logs and
-- services. An agent runs those without asking, so what isn't listed isn't
-- one: nothing that changes something, opens a browser, names another server
-- to talk to, or is there to show a secret. kubectl's and docker's are their
-- plugins'.

local risk = require("./risk")

local M = {}

--- The programs an agent is told of when they're installed (the acp plugin's
--- prompt), with spaces between, as what it can look into or work on goes
--- through them.
M.REACH = "kubectl helm argocd flux stern docker podman gh glab jira acli aws gcloud az terraform tofu "
	.. "ansible logcli promtool psql sqlite3 redis-cli journalctl systemctl ssh curl jq nix devenv"

-- The items of `text`, which has commas between, to look one up in.
local function set(text: string): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for item in string.gmatch(text, "[^,]+") do
		out[(string.gsub(item, "^%s+", ""))] = true
	end
	return out
end

-- The same, as a list.
local function list(text: string): { string }
	local out: { string } = {}
	for item in set(text) do
		table.insert(out, item)
	end
	return out
end

-- Whether every flag in `words` is one of `allowed`.
local function only_flags(words: { string }, allowed: { [string]: boolean }): boolean
	for i = 2, #words do
		local flag = string.match(words[i], "^%-[^=]*")
		if flag and not allowed[flag] then
			return false
		end
	end
	return true
end

-- What a program's commands that only look are: the words of each ("pr
-- list"), the flags with a value that may stand before them, and the flags,
-- by letter and by name, that make one of them do more. Lists have commas
-- between.
type Program = {
	looks: string,
	before: string?,
	short: string?,
	long: string?,
	ok: risk.Safe?,
}

-- `words` without the flags in `before` that stand in front of the command,
-- and their values. Any other flag there stays: the word after it could be
-- its value and look like a command.
local function from_command(words: { string }, before: { [string]: boolean }): { string }
	local i = 2
	while words[i] and string.sub(words[i], 1, 1) == "-" do
		local name = string.match(words[i], "^(%-%-?[%w%-]+)=")
		if before[name or words[i]] == nil then
			break
		end
		i += if name then 1 else 2
	end
	return table.move(words, i, #words, 2, { words[1] })
end

-- The flags that may stand before the command, by program.
local leading: { [string]: { [string]: boolean } } = {}

-- Says what `name`'s commands that only look are.
local function program(name: string, of: Program)
	local looks, long = set(of.looks), list(of.long or "")
	local before = set(of.before or "")
	leading[name] = before
	risk.safe_when(name, function(words: { string }): boolean
		local line = from_command(words, before)
		local command, found = "", false
		for i = 2, math.min(#line, 4) do
			command ..= (if i > 2 then " " else "") .. line[i]
			found = found or looks[command] == true
		end
		return found
			and not risk.does_more(words, of.short or "", long)
			-- As typed too, as what stands before the command counts.
			and (of.ok == nil or (of.ok(line) and of.ok(words)))
	end)
end

-- Whether `words` stay on the server the program is signed in to, naming no
-- other: what they ask for would go there.
local function stays(words: { string }): boolean
	for i = 2, #words do
		if string.match(words[i], "^%-[^%-]+R") then
			-- A repository after other short flags.
			return false
		end
		local word = string.gsub(words[i], "^%-R=?", "")
		word = string.gsub(word, "^%-%-repo=", "")
		if
			string.find(word, "://", 1, true)
			or string.find(word, "@[%w%.%-]+:")
			or string.match(word, "^[%w_%-]+%.[%w_%.%-]+:?%d*/")
		then
			return false
		end
	end
	return true
end

-- What of a project an API may be asked for. The rest can be a secret, or
-- have one in it: triggers, runners, variables, a project's own settings.
local API = set(
	"issues, pulls, merge_requests, pipelines, jobs, commits, releases, branches, tags, repository, "
		.. "contents, compare, actions, check-runs, check-suites, statuses, status, labels, milestones, "
		.. "events, deployments, environments, git, readme, topics, languages, contributors"
)
local API_SECRETS =
	{ "secret", "variable", "token", "hook", "key", "credential", "runner", "state" }

-- Whether `gh api` or `glab api` with `words` only gets something: an
-- address in the API, with flags about the answer alone. Any other flag can
-- make it a change.
local function api_gets(words: { string }): boolean
	local address: string? = nil
	local i = 3
	while i <= #words do
		local word = words[i]
		if word == "--jq" or word == "-q" then
			i += 1
		elseif string.sub(word, 1, 1) ~= "-" then
			if address then
				return false
			end
			address = string.lower(word)
		elseif word ~= "--paginate" and word ~= "--slurp" then
			return false
		end
		i += 1
	end
	if address == nil then
		return false
	end
	for _, word in API_SECRETS do
		if string.find(address, word, 1, true) then
			return false
		end
	end
	-- `group%2fproject` is one name; anything else written so hides what it is.
	local plain = string.gsub(address, "%%2f", "_")
	if string.find(plain, "..", 1, true) then
		return false
	end
	local what = string.match(plain, "^/?repos/[^/]+/[^/]+/([%w_%-]+)")
		or string.match(plain, "^/?projects/[^/]+/([%w_%-]+)")
	return what ~= nil and API[what] == true and not string.find(plain, "%", 1, true)
end

-- A forge's command line: `api` gets, and the rest stays on its own server.
local function forge(words: { string }): boolean
	return stays(words) and (words[2] ~= "api" or api_gets(words))
end

program("gh", {
	looks = "pr list, pr view, pr diff, pr checks, pr status, issue list, issue view"
		.. ", issue status, run list, run view, run watch, workflow list, workflow view"
		.. ", release list, release view, repo list, repo view, label list, search code"
		.. ", search commits, search issues, search prs, search repos, auth status, status"
		.. ", api",
	before = "-R, --repo",
	short = "wt",
	long = "web, show-token, hostname, template",
	ok = function(words)
		for i = 2, #words do
			-- gh reads the first of three as a server, dot or not.
			if words[2] ~= "api" and string.match(words[i], "^[^%s/]+/[^%s/]+/[^%s/]+$") then
				return false
			end
		end
		return forge(words)
	end,
})
program("glab", {
	looks = "mr list, mr ls, mr view, mr show, mr diff, mr issues, issue list, issue ls"
		.. ", issue view, issue show, incident list, incident view, ci list, ci ls, ci get"
		.. ", ci status, ci trace, pipeline list, pipeline get, pipeline status"
		.. ", pipeline trace, release list, release view, repo list, repo view"
		.. ", repo search, repo contributors, label list, milestone list, auth status, api",
	before = "-R, --repo",
	short = "wt",
	long = "web, show-token, hostname, with-variables",
	ok = forge,
})
program("jira", {
	looks = "issue list, issue view, epic list, sprint list, project list, board list"
		.. ", release list, me, serverinfo",
	short = "c",
	long = "config, web",
	ok = stays,
})
program("acli", {
	looks = "jira workitem view, jira workitem search, jira project list, jira project view"
		.. ", jira board search, jira sprint list-workitems, jira auth status",
	short = "w",
	long = "web",
	ok = stays,
})

-- What's in a release can hold passwords (`helm get`, and a status written
-- out in full), and a chart is fetched from wherever it says.
program("helm", {
	looks = "list, ls, status, history, version, search repo",
	before = "-n, --namespace, --kube-context",
	long = "kube-apiserver, kube-ca-file, kube-token, kube-insecure-skip-tls-verify"
		.. ", kube-tls-server-name, kubeconfig, registry-config, repository-config"
		.. ", repository-cache, post-renderer, debug",
	ok = function(words)
		return stays(words)
			and not (words[2] == "status" and risk.does_more(words, "o", { "output" }))
	end,
})
program("argocd", {
	looks = "app list, app get, app diff, app history, app logs, app resources"
		.. ", cluster list, proj list, proj get, repo list, version",
	short = "H",
	long = "server, config, auth-token, header, local, refresh, hard-refresh, insecure"
		.. ", plaintext, client-crt, client-crt-key, server-crt, show-params, core",
	ok = stays,
})

program("flux", {
	looks = "get, events, logs, tree, stats, version",
	before = "-n, --namespace, --context",
	long = "server, kubeconfig, token, insecure-skip-tls-verify, tls-server-name, cache-dir"
		.. ", certificate-authority, client-certificate, client-key",
	ok = stays,
})

-- Pods' logs, by what their names have in them. Its other flags read files.
local STERN_FLAGS = set(
	"--since, -s, --namespace, -n, --all-namespaces, -A, --container, -c, --exclude-container, -E, "
		.. "--selector, -l, --field-selector, --tail, --timestamps, -t, --context, --include, -i, "
		.. "--exclude, -e, --exclude-pod, --highlight, -H, --output, -o, --color, --no-follow, "
		.. "--container-state, --max-log-requests, --init-containers, --ephemeral-containers, "
		.. "--only-log-lines, --node"
)
risk.safe_when("stern", function(words: { string }): boolean
	return #words > 1 and only_flags(words, STERN_FLAGS)
end)

-- `plan` runs providers and what a module names, and an output can be a
-- secret.
for _, name in { "terraform", "tofu" } do
	program(name, { looks = "version, state list, workspace list, workspace show" })
end

-- Logs from Loki, from the server it's set up with. Its other flags name one,
-- sign in to it or write files, and `@FILE` reads flags from it.
local LOGCLI_FLAGS = set(
	"--since, --from, --to, --limit, --quiet, -q, --output, -o, --forward, --no-labels, --include-label, "
		.. "--exclude-label, --labels-length, --timezone, -z, --step, --interval, --batch, --org-id, "
		.. "--tail, -f, -t, --now, --analyze-labels"
)
program("logcli", {
	looks = "query, instant-query, labels, series, stats, volume",
	ok = function(words)
		for i = 2, #words do
			if string.sub(words[i], 1, 1) == "@" then
				return false
			end
		end
		return only_flags(words, LOGCLI_FLAGS)
	end,
})

-- The services of aws whose `describe-` and `list-` show how things are.
-- Others show what programs are given to run with too (lambda, ecs), which
-- can be passwords, or ask for what's in a bucket, which anyone can own.
local AWS = set(
	"acm, autoscaling, cloudtrail, cloudwatch, dynamodb, ec2, ecr, efs, eks, elasticache, elb, elbv2, "
		.. "health, iam, kms, logs, rds, route53, service-quotas, sns, sqs, sts"
)

-- What a machine starts with, and a tunnel's keys.
local AWS_HIDES =
	{ "attribute", "launch-template", "launch-config", "spot-", "vpn", "user-data", "client" }

-- Those that look with another name; `get-` is what secrets come with.
local AWS_LOOKS = set(
	"sts get-caller-identity, logs filter-log-events, logs get-log-events, logs tail, "
		.. "cloudwatch get-metric-data, cloudwatch get-metric-statistics, ecs list-clusters, "
		.. "ecs describe-clusters, ecs list-services, ecs describe-services, ecs list-tasks"
)
local AWS_BEFORE = set("--profile, --region, --output")
local AWS_MORE =
	list("endpoint-url, debug, no-verify-ssl, ca-bundle, cli-input-json, cli-input-yaml")
leading.aws = AWS_BEFORE

risk.safe_when("aws", function(words: { string }): boolean
	local line = from_command(words, AWS_BEFORE)
	local service, operation = line[2] or "", line[3] or ""
	local looks = AWS_LOOKS[`{service} {operation}`] == true
	if not (AWS[service] or looks) or risk.does_more(words, "", AWS_MORE) then
		return false
	end
	for i = 2, #words do
		-- A file or a page whose text it would send.
		if string.find(words[i], "://", 1, true) then
			return false
		end
	end
	for _, hides in AWS_HIDES do
		if string.find(operation, hides, 1, true) then
			return false
		end
	end
	return looks
		or string.match(operation, "^describe%-") ~= nil
		or string.match(operation, "^list%-") ~= nil
end)

-- What these programs' commands that look say so with. What comes after is
-- what they look at, whatever it's called.
local LOOK_WORDS = set("list, ls, view, show, get, status, search, diff, logs, trace, watch")

-- What changes something asks every time, also where you allowed the program
-- itself.
for _, name in { "gh", "glab", "jira", "acli", "argocd", "flux" } do
	risk.rule(name, function(words: { string }): string?
		local line = from_command(words, leading[name] or {})
		if line[2] == "search" then
			return nil
		elseif line[2] == "api" then
			for i = 3, #line do
				local word = line[i]
				if
					string.match(word, "^%-[fFX]")
					or string.match(word, "^%-%-method")
					or string.match(word, "^%-%-%a*%-?field")
					or string.match(word, "^%-%-input")
				then
					return `may send a change ({name} api {word})`
				end
			end
			return nil
		end
		for i = 2, math.min(#line, 4) do
			if LOOK_WORDS[line[i]] then
				return nil
			elseif risk.changes(line[i], i) and not (line[2] == "repo" and line[i] == "clone") then
				return `changes something ({name} {table.concat(line, " ", 2, i)})`
			end
		end
		return nil
	end)
end

risk.rule("aws", function(words: { string }): string?
	local line = from_command(words, AWS_BEFORE)
	local service, operation = line[2], line[3]
	if service == nil or operation == nil or string.sub(service, 1, 1) == "-" then
		return nil
	end
	for _, looks in
		{
			"^describe",
			"^list",
			"^get",
			"^head",
			"^ls$",
			"^tail$",
			"^filter",
			"^wait$",
			"^help$",
			"^batch%-get",
			"^query$",
			"^scan$",
			"^lookup",
		}
	do
		if string.match(operation, looks) then
			return nil
		end
	end
	return `changes the account (aws {service} {operation})`
end)

-- The machine itself: its logs, services, sockets and load.

for name in set("free, uptime, lsblk, lscpu, nproc, vmstat, iostat, pgrep, pstree") do
	risk.safe_when(name)
end

local JOURNALCTL_MORE = list(
	"rotate, vacuum-size, vacuum-time, vacuum-files, flush, sync, setup-keys, relinquish-var, "
		.. "smart-relinquish-var, update-catalog, cursor-file"
)
risk.safe_when("journalctl", function(words: { string }): boolean
	return not risk.does_more(words, "", JOURNALCTL_MORE)
end)

local SYSTEMCTL = set("status, show, cat, get-default")
-- Its flags without a value that may stand before the command, and those
-- with one. After any other, what looks like the command can be its value.
local SYSTEMCTL_BARE = set(
	"--user, --system, --no-pager, --failed, --all, -a, -l, --full, --no-legend, --plain, -q, --quiet"
)
local SYSTEMCTL_VALUED = set("-t, --type, --state, -n, --lines, -o, --output, -p, --property")

-- The command `words` give systemctl, "" for none, which lists the units;
-- nil when it can't be told.
local function systemctl_command(words: { string }): string?
	local i = 2
	while words[i] and string.sub(words[i], 1, 1) == "-" do
		local name = string.match(words[i], "^(%-%-[%w%-]+)=")
		if SYSTEMCTL_VALUED[name or words[i]] then
			i += if name then 1 else 2
		elseif SYSTEMCTL_BARE[words[i]] then
			i += 1
		else
			return nil
		end
	end
	return words[i] or ""
end

local function systemctl_looks(command: string): boolean
	return command == ""
		or SYSTEMCTL[command] == true
		or string.match(command, "^list%-%l") ~= nil
		or string.match(command, "^is%-%l") ~= nil
end

risk.safe_when("systemctl", function(words: { string }): boolean
	local command = systemctl_command(words)
	return command ~= nil
		and systemctl_looks(command)
		-- `-H` asks another machine, over ssh.
		and not risk.does_more(words, "HM", { "host", "machine", "root", "image" })
end)

risk.rule("systemctl", function(words: { string }): string?
	local command = systemctl_command(words)
	return if command and systemctl_looks(command)
		then nil
		else `may change what runs on the machine (systemctl {command or ""})`
end)

risk.safe_when("dmesg", function(words: { string }): boolean
	return not risk.does_more(
		words,
		"cCDEn",
		{ "clear", "read-clear", "console-on", "console-off", "console-level" }
	)
end)

risk.safe_when("ss", function(words: { string }): boolean
	for i = 2, #words do
		-- It looks a name up, which tells whoever owns it.
		if string.match(words[i], "[%w_%-]%.%a") then
			return false
		end
	end
	return not risk.does_more(words, "KDN", { "kill", "diag", "net" })
end)

risk.safe_when("lsof", function(words: { string }): boolean
	for i = 2, #words do
		if string.match(words[i], "^%-%a*D") and not string.match(words[i], "^%-iUDP") then
			return false
		elseif string.match(words[i], "@.*%a") then
			return false
		end
	end
	return true
end)

-- ip's things it shows, and its flags that only change how.
local IP_SHOWS = { "address", "link", "route", "neighbour", "rule" }
local IP_FLAGS = set("-4, -6, -s, -j, -p, -d, -o, -br, -brief, -json, -details, -stats")
local IP_VERBS = set("show, sh, list, ls")

risk.safe_when("ip", function(words: { string }): boolean
	local i = 2
	while IP_FLAGS[words[i] or ""] do
		i += 1
	end
	local thing, verb = words[i], words[i + 1]
	if thing == nil or not string.match(thing, "^%l+$") then
		return false
	end
	for _, name in IP_SHOWS do
		if string.sub(name, 1, #thing) == thing then
			return verb == nil
				or IP_VERBS[verb] == true
				or (verb == "get" and name == "route")
				-- Elsewhere `s` is `set`.
				or (verb == "s" and name == "address")
		end
	end
	return false
end)

return M
