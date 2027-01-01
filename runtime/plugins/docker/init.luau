-- Docker in the shell. `docker ps`'s rows are containers, in the docker
-- context the command ran against when it named one, to read the logs
-- of, open a shell in, inspect, restart or stop; the image each runs is
-- an object too, to inspect or pull. Containers complete the next docker
-- command acting on one.

local greed = require("@greed")
local core = require("@core")
local shell = require("@shell")

local parse = shell.parse

type Ran = shell.Ran
type Shell = shell.Shell
type Thing = shell.Thing

-- The flags that take a value: docker's own before its command, and those
-- of the commands acting on a container.
local VALUED: { [string]: boolean } = {
	["-H"] = true,
	["--host"] = true,
	["--config"] = true,
	["-l"] = true,
	["--log-level"] = true,
	["-n"] = true,
	["--tail"] = true,
	["--since"] = true,
	["--until"] = true,
	["-u"] = true,
	["--user"] = true,
	["-w"] = true,
	["--workdir"] = true,
	["-e"] = true,
	["--env"] = true,
}

-- The commands whose next word is a container.
local CONTAINER_COMMANDS: { [string]: boolean } = {
	logs = true,
	exec = true,
	stop = true,
	start = true,
	restart = true,
	inspect = true,
	rm = true,
	kill = true,
	attach = true,
	top = true,
	port = true,
	stats = true,
	pause = true,
	unpause = true,
}

-- `words`, a docker command line from its second word: the words that
-- aren't flags, and the context it names, if it does.
local function read_line(words: { string }): ({ string }, string?)
	local context: string? = nil
	local rest: { string } = {}
	local i = 2
	while i <= #words do
		local word = words[i]
		local named = string.match(word, "^%-%-context=(.*)$")
		if word == "--context" or word == "-c" then
			i += 1
			context = words[i]
		elseif named then
			context = named
		elseif VALUED[word] then
			i += 1
		elseif string.sub(word, 1, 1) ~= "-" then
			table.insert(rest, word)
		end
		i += 1
	end
	return rest, context
end

-- Whether `words` is a `docker ps` or `docker container ls` command line,
-- and the docker context it names, if it does.
local function listing(words: { string }): (boolean, string?)
	local rest, context = read_line(words)
	local lists = rest[1] == "ps"
		or (rest[1] == "container" and (rest[2] == "ls" or rest[2] == "ps"))
	return lists, context
end

-- The columns `docker ps` and `docker stats` print, the most useful first
-- (the order they show in), and the field of `--format json` each is read
-- from.
local PS_COLUMNS = {
	{ "NAMES", "Names" },
	{ "IMAGE", "Image" },
	{ "STATUS", "Status" },
	{ "PORTS", "Ports" },
	{ "CREATED", "RunningFor" },
	{ "COMMAND", "Command" },
	{ "CONTAINER ID", "ID" },
}
local STATS_COLUMNS = {
	{ "NAME", "Name" },
	{ "CPU %", "CPUPerc" },
	{ "MEM USAGE / LIMIT", "MemUsage" },
	{ "MEM %", "MemPerc" },
	{ "NET I/O", "NetIO" },
	{ "BLOCK I/O", "BlockIO" },
	{ "PIDS", "PIDs" },
	{ "CONTAINER ID", "ID" },
}

-- The names `columns` show under.
local function names_of(columns: { { string } }): { string }
	local names: { string } = {}
	for _, column in columns do
		table.insert(names, column[1])
	end
	return names
end

-- What `--format json` printed, `text`, a JSON object a line, as the table
-- with `columns`; nil when a line isn't one.
local function json_lines(text: string, columns: { { string } }): shell.Table?
	local rows: { { [string]: string } } = {}
	for _, line in string.split(text, "\n") do
		if string.match(line, "%S") then
			local ok, value = pcall(greed.json.decode, line)
			if not ok or type(value) ~= "table" then
				return nil
			end
			local row: { [string]: string } = {}
			for _, column in columns do
				local field = value[column[2]]
				row[column[1]] = if field == nil then "" else tostring(field)
			end
			table.insert(rows, row)
		end
	end
	return { columns = names_of(columns), rows = rows }
end

-- Whether `words` asks for its own output: a format, or only ids.
local function formatted(words: { string }): boolean
	for _, word in words do
		if
			word == "--format"
			or string.match(word, "^%-%-format=")
			or word == "-q"
			or word == "--quiet"
		then
			return true
		end
	end
	return false
end

-- Whether `words` is `docker stats` printing once.
local function stats_once(words: { string }): boolean
	local rest = read_line(words)
	return (rest[1] == "stats" or (rest[1] == "container" and rest[2] == "stats"))
		and table.find(words, "--no-stream") ~= nil
end

-- `docker` with `args`, in the context `value` came from.
local function docker(args: string, value: any): string
	local context = if value.context then " --context " .. shell.quote(value.context) else ""
	return `docker{context} {args}`
end

-- The docker object `name` of `kind`, in `context`, as a thing.
local function thing_of(kind: string, name: string, context: string?): Thing
	return {
		kind = kind,
		label = name,
		value = { name = name, context = context },
		key = if context then `{context}/{name}` else name,
	}
end

shell.kind({
	name = "docker",
	match = "docker",
	capture = function(block: Ran): any
		local words = parse.words(shell.command_line(block), greed.fs.dirs().home)
		if words == nil then
			return nil
		end
		local lists, context = listing(words)
		return if lists then { context = context } else nil
	end,
	row = function(row: { [string]: string }, captured: any): Thing?
		local name = row.NAMES or row.Names
		local id = row["CONTAINER ID"] or row.ID
		local which = if name and name ~= "" then name else id
		if which == nil or which == "" then
			return nil
		end
		local thing = thing_of("container", which, captured.context)
		-- The image it runs is an object of its own.
		local image_column = if row.IMAGE then "IMAGE" else "Image"
		local image = row[image_column]
		if image and image ~= "" then
			thing.cells = { [image_column] = thing_of("image", image, captured.context) }
		end
		return thing
	end,
	called = function(): (string, string)
		return "container", "containers"
	end,
	-- A container is known by its name, which docker prints last.
	order = names_of(PS_COLUMNS),
	-- Read as data when stages follow: the listing and `stats --no-stream`
	-- as they print JSON.
	structured = function(words: { string }): string?
		if formatted(words) or not (listing(words) or stats_once(words)) then
			return nil
		end
		local quoted: { string } = {}
		for _, word in words do
			table.insert(quoted, shell.quote(word))
		end
		return table.concat(quoted, " ") .. " --format json"
	end,
	from_json = function(_value: any, text: string): shell.Table?
		local stats = string.find(text, '"CPUPerc"', 1, true) ~= nil
		return json_lines(text, if stats then STATS_COLUMNS else PS_COLUMNS)
	end,
	complete = {
		docker = function(words: { string }, _shell: Shell): ((value: any) -> string?)?
			if string.sub(words[#words] or "", 1, 1) == "-" then
				return nil
			end
			local rest, context = read_line(table.move(words, 1, #words - 1, 1, {}))
			if not CONTAINER_COMMANDS[rest[1]] or #rest ~= 1 then
				return nil
			end
			return function(value: any): string?
				return if value.context == context then value.name else nil
			end
		end,
	},
})

core.objects.kind({
	name = "container",
	doc = "A docker container, by its name and docker context",
	fresh = shell.fresh(function(value: any): string
		return docker(`ps -a --filter {shell.quote(`name=^{value.name}$`)}`, value)
	end),
})

shell.action_command("container", "logs", function(value: any): string
	return docker(`logs --tail 200 {shell.quote(value.name)}`, value)
end, { doc = "The end of what it logged", default = true })
shell.action_command("container", "follow logs", function(value: any): string
	return docker(`logs -f --tail 50 {shell.quote(value.name)}`, value)
end, { doc = "What it logs, as it logs it", follow = true })
shell.action_command("container", "shell", function(value: any): string
	return "!" .. docker(`exec -it {shell.quote(value.name)} sh`, value)
end, { doc = "A shell in it, in a terminal" })
shell.action_command("container", "inspect", function(value: any): string
	return docker(`inspect {shell.quote(value.name)}`, value)
end, { doc = "Everything docker knows about it, as JSON" })
shell.action_command("container", "restart", function(value: any): string
	return docker(`restart {shell.quote(value.name)}`, value)
end, { doc = "Stop it and start it again", danger = true })
shell.action_command("container", "stop", function(value: any): string
	return docker(`stop {shell.quote(value.name)}`, value)
end, { doc = "Stop it", danger = true })

core.objects.kind({ name = "image", doc = "A docker image, by its name and docker context" })

shell.action_command("image", "inspect", function(value: any): string
	return docker(`image inspect {shell.quote(value.name)}`, value)
end, { doc = "Everything docker knows about it, as JSON", default = true })
shell.action_command("image", "history", function(value: any): string
	return docker(`image history {shell.quote(value.name)}`, value)
end, { doc = "The layers it's made of" })
shell.action_command("image", "pull", function(value: any): string
	return docker(`pull {shell.quote(value.name)}`, value)
end, { doc = "Fetch it again, for what's newest under its name" })

-- The docker commands that only look, and those of `docker OBJECT ...`
-- (`container ls`, `compose logs`).
local LOOKS: { [string]: boolean } = {
	ps = true,
	images = true,
	logs = true,
	inspect = true,
	version = true,
	info = true,
	stats = true,
	top = true,
	events = true,
	history = true,
	search = true,
	port = true,
	diff = true,
	ls = true,
	config = true,
	df = true,
	show = true,
}
local GROUPS: { [string]: boolean } = {
	container = true,
	image = true,
	volume = true,
	network = true,
	context = true,
	compose = true,
	system = true,
	builder = true,
}

-- podman takes docker's commands. It also takes its own flags after one, and
-- these name another server or what it runs.
local PODMAN_MORE = {
	"url",
	"identity",
	"connection",
	"config",
	"root",
	"runroot",
	"runtime",
	"runtime-flag",
	"conmon",
	"hooks-dir",
	"module",
	"storage-opt",
	"tmpdir",
}

for _, name in { "docker", "podman" } do
	-- What `words` does that's risky, when an agent runs it.
	core.risk.rule(name, function(words: { string }): string?
		local rest = read_line(words)
		local command = rest[1]
		if command and GROUPS[command] then
			command = rest[2]
		end
		if command == nil or LOOKS[command] then
			return nil
		elseif command == "exec" or command == "run" or command == "cp" then
			return `runs or puts something in a container ({name} {command})`
		end
		return `changes containers, images or volumes ({name} {command})`
	end)

	-- Looking runs unasked; `docker config` alone is swarm's configs, which
	-- it also creates and removes. Only `--context` may stand before the
	-- command: another flag's value could be taken for it, and `--config` names
	-- a folder with programs docker runs.
	core.risk.safe_when(name, function(words: { string }): boolean
		if name == "podman" and core.risk.does_more(words, "", PODMAN_MORE) then
			return false
		end
		local at = 2
		while words[at] == "--context" or words[at] == "-c" do
			at += 2
		end
		local command = words[at]
		if command == "config" then
			return false
		elseif command and GROUPS[command] then
			at += 1
			command = words[at]
		end
		if command == "config" and #words > at then
			-- `docker compose config -o FILE` writes it.
			return false
		end
		return command ~= nil and LOOKS[command] == true
	end)
end

return {}
