-- Which command lines change or destroy something that matters, so an
-- agent running one is asked about it every time: `kubectl delete`, `git
-- push --force`, `curl -X DELETE`, `rm -rf`. Each program's rules say why
-- a command of it is risky, given its words; the plugin that knows a
-- program adds its rules (kubectl's are the kubernetes plugin's).
--
-- It finds every command of a pipeline or list (`a | b && c; d`, and what's
-- inside `$(...)`), past `env`, `nohup` and variable assignments. What's
-- risky is there to catch mistakes, not someone hiding a command. What's
-- safe (`safe`, `looks`) runs unasked, so it's the other way round: a line
-- it can't follow, or a program or flag it doesn't know, isn't.

local greed = require("@greed")
local registry = require("./registry")
local shell_line = require("./shell_line")

local M = {}

--- Why a command (its words, the program first, as typed) is risky, or nil
--- when it isn't.
export type Rule = (words: { string }) -> string?

type Entry = { program: string, rule: Rule }

local rules: { Entry } = {}

-- The words of `words`, to look one up in.
local function set(words: string): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, word in string.split(words, " ") do
		out[word] = true
	end
	return out
end

-- Words after which `--help` goes to what they run, and programs that take
-- it for something else.
local PASSES_ON = set("run exec x foreach submodule bisect xtask extension plugin")
local NO_HELP: { [string]: boolean } = { ip = true }

-- Whether `words` only ask for help, which programs answer by printing it:
-- `--help` at the very end after plain words, as in `jj git push --help`, or
-- `--version` alone. Anywhere else they can be taken back (`--help=false`) or
-- be a flag's value, and some take `--version` for what to install.
local function only_help(words: { string }): boolean
	local last = words[#words]
	if #words == 2 and last == "--version" then
		return true
	elseif #words < 2 or last ~= "--help" or NO_HELP[words[1]] then
		return false
	end
	for i = 2, #words - 1 do
		if not string.match(words[i], "^%a[%w%-]*$") or PASSES_ON[words[i]] then
			return false
		end
	end
	return true
end

--- Adds `rule` for commands running `program` (its name, without a
--- folder), until the plugin that added it goes.
function M.rule(program: string, rule: Rule)
	local entry: Entry = { program = program, rule = rule }
	greed.plugin.cleanup(registry.put(rules, entry, function(other: Entry): boolean
		return other == entry
	end))
end

-- Greed's own commands that do something an agent should ask about, by
-- name: why.
local editor_commands: { [string]: string } = {}

--- Says running Greed's command `name` is risky for an agent, and `why`
--- ("sends the mail being written"), until the plugin that said so goes.
function M.editor_command(name: string, why: string)
	greed.plugin.cleanup(registry.set(editor_commands, name, why))
end

-- The options an agent should ask about before setting, by name: why.
local options: { [string]: string } = {}

-- The commands that set options.
local SETTING = { "set", "toggle-option" }

--- Says an agent setting option `name` is risky, and `why` ("changes
--- where agents may send without asking"), until the plugin that said so
--- goes.
function M.option(name: string, why: string)
	greed.plugin.cleanup(registry.set(options, name, why))
end

-- Why setting each option is risky, by name: what `M.option` said, and any
-- that code needs a capability to set, as its value is run or lets others
-- in. An agent has the user's `:set`, which needs none.
local function risky_options(): { [string]: string }
	local risky: { [string]: string } = {}
	for _, option in greed.option.list() do
		if option.needs then
			risky[option.name] =
				`changes {option.name}, which takes the capability "{option.needs}"`
		end
	end
	for name, why in options do
		risky[name] = why
	end
	return risky
end

-- Why `words` after `:set` are risky: one names such an option, in any of
-- the forms `:set` takes (NAME, NAME=VALUE, NAME!, noNAME, invNAME).
local function of_setting(words: { any }): string?
	local risky = risky_options()
	for _, word in words do
		local name = string.match(tostring(word), "^[^=!]+")
		if name then
			local why = risky[name]
				or risky[(string.gsub(name, "^no", ""))]
				or risky[(string.gsub(name, "^inv", ""))]
			if why then
				return why
			end
		end
	end
	return nil
end

--- Why running Greed's command `name` with `args` is risky for an agent,
--- or nil.
function M.of_editor_command(name: string, args: { any }?): string?
	local why = editor_commands[name]
	if why then
		return why
	elseif type(args) == "table" and table.find(SETTING, name) then
		return of_setting(args)
	end
	return nil
end

-- A word that runs the command after it. `valued` matches those of its flags
-- whose value is the next word, and `harmless` those that change nothing
-- about what runs; without `harmless` it does more than run it.
type Runner = { valued: string?, harmless: { string }? }

local RUNNERS: { [string]: Runner } = {
	sudo = { valued = "^%-[ughpCDRTU]$" },
	doas = { valued = "^%-[uC]$" },
	env = { valued = "^%-[uCS]$", harmless = {} },
	-- It writes what's printed to nohup.out.
	nohup = {},
	time = { valued = "^%-[fo]$", harmless = { "^%-p$" } },
	command = { harmless = { "^%-[pvV]+$" } },
	exec = { valued = "^%-a$", harmless = {} },
	nice = { valued = "^%-n$", harmless = {} },
	timeout = { valued = "^%-[ks]$", harmless = {} },
	-- `-I x` puts what it reads where x is, the program's name too.
	xargs = {
		valued = "^%-[0rtx]*[nPLIdsaE]$",
		harmless = { "^%-[0rtx]+$", "^%-[nPL]%d*$", "^%-I{}$" },
	},
}

-- Shell words a command can follow, and whether a line with them can still
-- be safe: Greed doesn't follow conditions and loops.
local BEFORE_COMMAND: { [string]: boolean } = {
	["{"] = true,
	["}"] = true,
	["!"] = false,
	["if"] = false,
	["then"] = false,
	["elif"] = false,
	["else"] = false,
	["while"] = false,
	["until"] = false,
	["do"] = false,
}

-- Words that run what follows as another user.
local AS_ROOT: { [string]: boolean } = { sudo = true, doas = true }

-- Variables that change nothing about what a program does beyond how its
-- output looks; so do ones in small letters, which only the line uses, but
-- for npm's settings and proxies.
local HARMLESS: { [string]: boolean } = {
	LANG = true,
	LC_ALL = true,
	TZ = true,
	NO_COLOR = true,
	COLUMNS = true,
	RUST_BACKTRACE = true,
	RUST_LOG = true,
}

-- What comes before the program `typed` runs, like `env`, variables and `{`,
-- worked out: the program's own words, whether what's before it changes
-- nothing about what runs, and whether xargs gives it more words.
local function unwrap(typed: { string }): ({ string }, boolean, boolean)
	local i, plain, from_input = 1, true, false
	while i <= #typed do
		local word = typed[i]
		local variable = string.match(word, "^([%a_][%w_]*)=")
		local runner = RUNNERS[word]
		i += 1
		if variable then
			-- One like PATH changes what runs.
			plain = plain
				and (
					HARMLESS[variable]
					or not string.find(variable, "%u")
						and not string.find(variable, "^npm_")
						and not string.find(variable, "_proxy$")
				)
		elseif BEFORE_COMMAND[word] ~= nil then
			plain = plain and BEFORE_COMMAND[word]
		elseif runner then
			from_input = from_input or word == "xargs"
			local harmless = runner.harmless
			plain = plain and harmless ~= nil
			while typed[i] and string.sub(typed[i], 1, 1) == "-" do
				local flag = typed[i]
				local known = false
				for _, pattern in harmless or {} :: { string } do
					known = known or string.match(flag, pattern) ~= nil
				end
				plain = plain and known
				i += if runner.valued and string.match(flag, runner.valued) then 2 else 1
			end
			if word == "timeout" then
				-- How long.
				i += 1
			end
			-- Alone they do something else: `env` prints the environment.
			plain = plain and i <= #typed
		else
			i -= 1
			break
		end
	end
	return table.move(typed, i, #typed, 1, {}), plain, from_input
end

-- A line as `M.commands` gives it, and what `M.safe` needs besides: the
-- commands with words only the shell knows, and whether the rest is plain.
type Read = {
	commands: { { string } },
	root: boolean,
	dynamic: { [{ string }]: boolean },
	expands: boolean,
	plain: boolean,
}

local function read(line: string): Read
	local from = shell_line.read(line)
	local out: Read = {
		commands = {},
		root = false,
		dynamic = {},
		expands = from.expands,
		plain = not from.writes and not from.unsure,
	}
	for _, typed in from.commands do
		for _, word in typed do
			out.root = out.root or AS_ROOT[word] == true
		end
		local words, plain, from_input = unwrap(typed)
		out.plain = out.plain and plain
		-- What xargs is given can name any file.
		out.expands = out.expands or from_input
		if #words > 0 then
			table.insert(out.commands, words)
			out.dynamic[words] = from.dynamic[typed] or from_input
		end
	end
	return out
end

--- The commands in `line` (each of a pipeline or list, and what's inside
--- `$(...)`), each as its words from the program it runs, quotes taken
--- off; and whether any of them runs as root.
function M.commands(line: string): ({ { string } }, boolean)
	local found = read(line)
	return found.commands, found.root
end

--- Why `line` is risky to run: what the first risky command in it does,
--- by its program's rules, or else that something in it runs as root; nil
--- when nothing in it is.
function M.of(line: string): string?
	local found, root = M.commands(line)
	for _, words in found do
		local program = M.program(words)
		for _, entry in rules do
			if entry.program == program and not only_help(words) then
				local ok, why = pcall(entry.rule, words)
				if ok and why then
					return why
				end
			end
		end
	end
	return if root then "runs as root" else nil
end

--- The name of the program `words` run, without its folder.
function M.program(words: { string }): string
	return string.match(words[1], "([^/]+)$") or words[1]
end

--- Whether `words` has any of `flags`, alone or with a value (`--force`,
--- `--force=true`), or a short one among others (`-rf` has `-f`).
function M.has_flag(words: { string }, flags: { string }): boolean
	for _, word in words do
		for _, flag in flags do
			if word == flag or string.sub(word, 1, #flag + 1) == flag .. "=" then
				return true
			end
			local short = string.match(flag, "^%-(%a)$")
			if short and string.match(word, "^%-%a+$") and string.find(word, short, 2, true) then
				return true
			end
		end
	end
	return false
end

--- The words of `words` that aren't flags, from the second.
function M.args(words: { string }): { string }
	local out: { string } = {}
	for i = 2, #words do
		if string.sub(words[i], 1, 1) ~= "-" then
			table.insert(out, words[i])
		end
	end
	return out
end

-- `words` from the subcommand: past the flags before it, and the values of
-- those in `valued` (git's `-C dir`). Empty when one isn't in `allowed`,
-- if that's given.
local function subcommand(
	words: { string },
	valued: { [string]: boolean },
	allowed: { [string]: boolean }?
): { string }
	local i = 2
	while i <= #words and string.sub(words[i], 1, 1) == "-" do
		if allowed and not allowed[words[i]] then
			return {}
		end
		i += if valued[words[i]] then 2 else 1
	end
	return table.move(words, i, #words, 1, {})
end

--- Whether a command (its words, the program first) is safe: it only
--- looks, or builds and tests what's there, changing nothing else.
export type Safe = (words: { string }) -> boolean

type SafeEntry = { program: string, safe: Safe? }

local safe_rules: { SafeEntry } = {}

--- Says commands running `program` are safe when `safe` says so of their
--- words (always, without it), until the plugin that said so goes.
function M.safe_when(program: string, safe: Safe?)
	local entry: SafeEntry = { program = program, safe = safe }
	greed.plugin.cleanup(registry.put(safe_rules, entry, function(other: SafeEntry): boolean
		return other == entry
	end))
end

-- Whether a rule says `words` are safe. With words only the shell knows
-- (`dynamic`), only for a program that's safe whatever it's given.
local function known_safe(words: { string }, dynamic: boolean): boolean
	-- By its name, as you'd type it: `./ls` is any program at all.
	local program = words[1]
	for _, entry in safe_rules do
		if entry.program == program then
			local safe = entry.safe
			if safe == nil or (not dynamic and only_help(words)) then
				return true
			elseif not dynamic then
				local ok, yes = pcall(safe, words)
				if ok and yes == true then
					return true
				end
			end
		end
	end
	return false
end

-- Whether Greed knows which commands of `program`, as typed, are safe.
local function has_rule(program: string): boolean
	for _, entry in safe_rules do
		if entry.program == program then
			return true
		end
	end
	return false
end

local function all_safe(found: Read): boolean
	if found.root or not found.plain or #found.commands == 0 then
		return false
	end
	for _, words in found.commands do
		if not known_safe(words, found.dynamic[words] == true) then
			return false
		end
	end
	return true
end

--- Whether `line` is safe to run: every command in it is one a rule
--- (`safe_when`) says only looks, or builds and tests, and nothing goes
--- into a file. A command no rule knows isn't, nor one run as root, nor a
--- line that can't be followed.
function M.safe(line: string): boolean
	return all_safe(read(line))
end

-- Programs that count as safe for building and testing, which runs code.
local BUILDS: { [string]: boolean } = { cargo = true, go = true }

-- Words that show more than the files named, by program, in any case: the
-- environment or a config, where keys and passwords are, or files named
-- inside a script or another file.
local SHOWS_MORE: { [string]: { string } } = {
	jq = { "%f[%w]env%f[%W]", "import", "include", "^%-%a*f", "^%-%-from%-f" },
	awk = { "environ", "argv", "symtab" },
	git = { "^config$" },
	jj = { "^config$", "config%s*%(" },
	ps = { "^%w*e%w*$", "^%-%a*E", "environ" },
	sort = { "^%-%-fil" },
	sqlite3 = { "readfile", "[fl]sdir", "zipfile", "^file:" },
	-- Containers and pods have passwords in their environment; `search`
	-- sends its words to Docker Hub.
	docker = { "^config$", "^top$", "^history$", "^search$" },
	podman = { "^config$", "^top$", "^history$", "^search$" },
	kubectl = { "^dump$" },
	-- Their `--jq` has jq's.
	gh = { "%f[%w]env%f[%W]", "%$__" },
	glab = { "%f[%w]env%f[%W]", "%$__" },
}

-- Words that show how a thing is set up, by program: its environment too,
-- where passwords can be.
local SHOWS_ENV: { [string]: { string } } = {
	docker = { "^inspect$" },
	podman = { "^inspect$" },
	kubectl = { "^describe$", "yaml", "json", "template", "custom%-columns" },
	systemctl = { "^show$", "^cat$" },
	argocd = { "yaml", "json" },
}

-- Programs whose words name things elsewhere, like a log group called
-- /aws/lambda/shop, and never a file to read: their rules see to that.
local NO_FILES = set("aws gh glab jira acli flux stern df")

-- Programs that take a pattern before the files.
local PATTERN_FIRST = set("grep egrep fgrep rg")

-- Whether the first word of `words` that isn't a flag is no file: sed's and
-- awk's program, or a pattern that isn't given with a flag.
local function starts_with_text(words: { string }): boolean
	local program = words[1]
	if PATTERN_FIRST[program] then
		for i = 2, #words do
			if string.match(words[i], "^%-[^%-]*[ef]") or string.match(words[i], "^%-%-[rf]%l") then
				return false
			end
		end
		return true
	end
	return program == "sed" or program == "awk"
end

-- Whether every file `words` names is one `inside` says yes to. Any word
-- may be a file, alone or after a flag, `=`, `:` or `,`.
local function stays(words: { string }, inside: (path: string) -> boolean): boolean
	local program = words[1]
	if program == "cd" then
		-- Alone it goes home, and `cd -` back to wherever.
		if #words ~= 2 or words[2] == "-" then
			return false
		end
	end
	if NO_FILES[program] then
		return true
	end
	local script = starts_with_text(words)
	for i = 2, #words do
		local word = words[i]
		if script and string.sub(word, 1, 1) ~= "-" then
			script = false
			continue
		end
		-- After short flags (`-rf../x`) it starts at the first of these.
		local path: string? = if string.match(word, "^%-[^%-]")
			then string.match(word, "[/~.].*$") or ""
			else word
		while path do
			if string.match(path, "^~[^/]") or not inside(path) then
				return false
			end
			path = string.match(path, "^[^=:,]*[=:,](.*)$")
		end
	end
	return true
end

--- What may run besides what only looks: what shows how a thing is set up
--- (`kubectl describe`), and builds and tests of what's in the folder.
export type More = { setup: boolean?, builds: boolean? }

-- Whether a word of `words` after the program has one of `patterns`.
local function has_any(words: { string }, patterns: { string }?): boolean
	for _, pattern in patterns or {} :: { string } do
		for i = 2, #words do
			if string.find(words[i], pattern) or string.find(string.lower(words[i]), pattern) then
				return true
			end
		end
	end
	return false
end

-- Whether `words` name config maps, which are there to hold settings,
-- passwords among them: `cm`, `cm/web`, `pods,configmaps.v1.`.
local function config_maps(words: { string }): boolean
	for i = 2, #words do
		for _, part in string.split(string.lower(words[i]), ",") do
			local kind = string.match(part, "^[^%./]*")
			if kind == "cm" or kind == "configmap" or kind == "configmaps" then
				return true
			end
		end
	end
	return false
end

-- Whether `words`, known to be safe, only look: they don't build or test,
-- nor show more than the files they name, but for what `more` allows.
local function only_look(words: { string }, more: More?): boolean
	local program = words[1]
	local also: More = more or {}
	if BUILDS[program] and not also.builds or has_any(words, SHOWS_MORE[program]) then
		return false
	elseif has_any(words, SHOWS_ENV[program]) then
		return also.setup == true and not (program == "kubectl" and config_maps(words))
	end
	return true
end

-- Whether Greed knows that `words` only look, or do no more than `more`
-- allows.
local function known_to_look(words: { string }, more: More?): boolean
	return known_safe(words, false) and only_look(words, more)
end

-- `line` read, when it can be followed and is plain: nothing in it is risky,
-- writes into a file, or names files only the shell knows. Nil otherwise.
local function followed(line: string): Read?
	local found = read(line)
	if found.root or not found.plain or found.expands or #found.commands == 0 or M.of(line) then
		return nil
	end
	return found
end

--- Whether `line` only looks, at nothing but files `inside` says yes to
--- (given each path as typed), so it can run without asking: like `safe`,
--- but not builds and tests, nor what may show the environment, unless `more`
--- says so, nor a line whose words only the shell knows, as `$HOME` can be
--- anywhere.
function M.looks(line: string, inside: (path: string) -> boolean, more: More?): boolean
	local found = read(line)
	if found.expands or not all_safe(found) then
		return false
	end
	local moves, here = false, false
	for _, words in found.commands do
		if not only_look(words, more) or not stays(words, inside) then
			return false
		end
		moves = moves or words[1] == "cd"
		if words[1] == "git" or words[1] == "jj" then
			here = true
			moves = moves or M.has_flag(words, { "-C", "-R", "--repository" })
		end
		here = here or BUILDS[words[1]] == true
	end
	-- Another folder's repository can name programs to run in its config, and
	-- a build there is someone else's code.
	return not (moves and here)
end

--- Whether `words` has a flag that makes its program do more than look: one
--- of the letters `short`, alone or among others (`-uo`), or of the names
--- `long`, whole or cut short as many programs take them (`--out=x`).
function M.does_more(words: { string }, short: string, long: { string }): boolean
	for i = 2, #words do
		local name = string.match(words[i], "^%-%-([^=]+)")
		if name then
			for _, one in long do
				if string.sub(one, 1, #name) == name then
					return true
				end
			end
		elseif short ~= "" and string.match(words[i], `^%-[^%-]*[{short}]`) then
			return true
		end
	end
	return false
end

-- Programs whose second word says what they do, and those whose every word
-- is one more thing to do. Any other may do anything with its arguments, so
-- a command of it is only like itself.
local SUBCOMMANDS =
	set("cargo go git jj gh glab aws npm pnpm yarn bun uv pip pip3 docker kubectl terraform")
local TARGETS = set("make just ninja task rake gradle mvn")

-- Words that say too little: they run what they're given, set what runs
-- later, or may throw work away.
local VAGUE = set(
	"run exec x dlx shell develop eval node explore workspace workspaces recursive tool util watch "
		.. "api config configure set alias rebase bisect submodule difftool filter-branch clone "
		.. "checkout switch"
)

-- Commands whose third word says what they do: `gh pr merge`, `npm run test`.
local NESTED: { [string]: boolean } = {}
for _, name in
	string.split(
		"gh,glab,aws,jj git,jj bookmark,jj b,jj op,jj workspace,jj file,git remote,git stash,"
			.. "git worktree,docker compose,docker container,docker image,docker volume,"
			.. "docker network,npm run,pnpm run,yarn run,bun run,cargo xtask,cargo make,uv pip,go mod",
		","
	)
do
	NESTED[name] = true
end

local NAME = "^%a[%w_:%-]*$"

-- What to call the kind of command `words` is: `cargo test`, `gh pr merge`,
-- or `make`. Nil for one that's only like itself.
local function kind_of(words: { string }): string?
	local name = words[1]
	if TARGETS[name] then
		for i = 2, #words do
			if string.match(words[i], NAME) then
				name ..= " " .. words[i]
			elseif not string.match(words[i], "^%-[njkBs]+%d*$") then
				return nil
			end
		end
		return name
	elseif
		not SUBCOMMANDS[name]
		or M.has_flag(words, { "--tool" })
		or M.does_more(
			words,
			"",
			{ "config-file", "config-toml", "exec", "upload-pack", "script-shell", "force" }
		)
	then
		return nil
	end
	local last = if NESTED[name] or NESTED[`{name} {words[2]}`] then 3 else 2
	for i = 2, last do
		local word = words[i]
		if word == nil or not string.match(word, NAME) then
			return nil
		end
		name ..= " " .. word
		if VAGUE[word] and not NESTED[name] then
			return nil
		end
	end
	-- With a flag that makes it do more or less than its name says, a yes
	-- to one isn't a yes to the other: `git log --output=x`.
	return if known_safe(words, false) == known_safe(string.split(name, " "), false)
		then name
		else nil
end

--- The kinds of command `line` runs, for allowing more of the same:
--- `cargo test` for "cargo test -q 2>&1 | tail". Those that only look
--- aren't named. Nil when it can't be told, or it does what a kind doesn't
--- say: it goes into a file or outside `inside`, or runs what it's given.
function M.kinds(line: string, inside: (path: string) -> boolean): { string }?
	local found = read(line)
	if found.root or not found.plain or found.expands then
		return nil
	end
	local out: { string } = {}
	for _, words in found.commands do
		if found.dynamic[words] or not stays(words, inside) then
			return nil
		elseif not known_to_look(words) then
			local kind = kind_of(words)
			if kind == nil then
				return nil
			elseif not table.find(out, kind) then
				table.insert(out, kind)
			end
		end
	end
	return if #out > 0 then out else nil
end

--- Whether `line` needs no asking when what starts with one of `starts`
--- ("kubectl describe", "az vm list") doesn't: a command in it does, and
--- the others do too or only look (`looks`, with `inside`). Nothing risky
--- does, whatever it starts with, nor a line that can't be followed or
--- writes into a file.
function M.begins(line: string, starts: { string }, inside: (path: string) -> boolean): boolean
	local found = followed(line)
	if found == nil then
		return false
	end
	local function starts_so(words: { string }): { string }?
		for _, start in starts do
			local said = string.split(start, " ")
			local same = start ~= ""
			for i, word in said do
				same = same and words[i] == word
			end
			if same then
				return said
			end
		end
		return nil
	end
	local any = false
	for _, words in found.commands do
		-- What's allowed is allowed here, not in a folder it goes to first.
		if found.dynamic[words] or words[1] == "cd" then
			return false
		end
		local start = starts_so(words)
		if start then
			-- Allowing what looks doesn't allow more of it: another server,
			-- a secret, or files elsewhere.
			if
				known_safe(start, false) and not (known_safe(words, false) and stays(words, inside))
			then
				return false
			end
			any = true
		elseif not (known_to_look(words) and stays(words, inside)) then
			return false
		end
	end
	return any
end

-- Programs that run whatever they're given, where a line doesn't say what.
local RUNS_ANYTHING = set(
	"sh bash dash ksh zsh fish nu env sudo doas xargs eval exec source . python python2 python3 perl "
		.. "ruby node deno bun npx pnpx nix nix-shell devenv uv uvx pipx setsid parallel watch make just "
		.. "task rake nohup time timeout command nice script expect tclsh osascript busybox toybox stdbuf "
		.. "systemd-run strace ltrace gdb lldb lua luajit php vi vim nvim emacs claude codex opencode ansible "
		.. "ansible-playbook chroot unshare nsenter flock entr su pkexec tmux screen"
)
-- Those that send what they're given to where it says.
local SENDS = set(
	"curl wget http https xh nc ncat netcat socat telnet ftp sftp scp rsync dig host nslookup drill ping "
		.. "traceroute mail sendmail openssl"
)

-- Those that are there to show secrets, and those that are there to change
-- files: nothing for a model to judge.
local NEVER_LOOKS = set(
	"printenv pass gopass op bw security secret-tool vault gpg age sops touch cp mv tee tar unzip truncate "
		.. "crontab mkdir ln install chmod chown patch"
)
-- The programs Greed has no rules for that the decision model may judge with
-- nobody there. Any other could do anything, so a job has to be allowed it.
local JUDGED_ALONE = set("az gcloud")

--- Whether `program`, as typed, runs whatever it's given, of any version
--- (`python3.12`).
function M.runs_anything(program: string): boolean
	local name = M.program({ program })
	return RUNS_ANYTHING[name] == true
		or RUNS_ANYTHING[(string.gsub(name, "%-?[%d%.]+$", ""))] == true
end

-- What changes something, among the words that say what a command does.
local CHANGES = set(
	"create delete remove rm merge close reopen edit update rerun retry cancel trigger sync rollback approve "
		.. "revoke comment note review ready upload download transfer archive unarchive rename disable "
		.. "enable lock unlock pin set unset restart stop start kill terminate reboot suspend resume "
		.. "reconcile apply import export move assign transition link add fork bootstrap uninstall install "
		.. "patch run exec ssh checkout clone deploy undeploy invoke call rest interactive cp mv rsync login "
		.. "logout drain cordon scale resize reset failover push publish send write put insert drop "
		.. "truncate purge destroy attach detach submit init new grant migrate modify register deregister "
		.. "promote replace activate"
)

--- Whether `word`, the one at `i` of a command, says it changes something:
--- `delete`, or `delete-resource`. The first after the program can be what
--- it's about instead (`gh run list`, `gh deploy-key list`).
function M.changes(word: string, i: number): boolean
	if CHANGES[word] then
		return i > 2 or word ~= "run"
	end
	local verb = string.match(word, "^(%l+)%-")
	return i > 2 and verb ~= nil and CHANGES[verb] == true
end

-- What names a secret, or where they're kept.
local SECRET_PLACES = {
	"%.ssh",
	"%.aws",
	"%.gnupg",
	"%.netrc",
	"%.kube",
	"%.env%f[%W]",
	"credential",
	"id_rsa",
	"id_ed25519",
	"environ",
	"shadow",
	"cookie",
	"keyring",
	"keyvault",
	"keychain",
	"secret",
	"token",
	"passw",
	"private",
}

-- Whether a word of `words` names a secret, or a file that could be anyone's:
-- in a home, the system's view of programs, or not named in full.
local function personal(words: { string }): boolean
	for i = 2, #words do
		local word = words[i]
		if
			string.find(word, "~", 1, true)
			or string.find(word, "..", 1, true)
			or string.match(word, "^/$")
			or string.find(word, "/home", 1, true)
			or string.find(word, "/root", 1, true)
			or string.find(word, "/Users", 1, true)
			or string.find(word, "/proc", 1, true)
			or (string.find(word, "^/") and string.find(word, "[*?%[]"))
		then
			return true
		end
	end
	return has_any(words, SECRET_PLACES)
end

-- Whether `words`, of a program Greed has no rules for, may be a command that
-- only looks, as far as can be told from its words.
local function may_look(words: { string }): boolean
	local name = M.program(words)
	-- By a path it's any program at all.
	if words[1] ~= name or M.runs_anything(name) or NEVER_LOOKS[name] or personal(words) then
		return false
	end
	for i = 2, #words do
		if M.changes(words[i], i) then
			return false
		end
	end
	return true
end

-- Whether what `words`, an ssh command, runs there can be told, and may only
-- look: what Greed knows has to, as it does here.
local function ssh_tells(words: { string }): boolean
	local host = words[2]
	if
		#words < 3
		or host == nil
		or string.sub(host, 1, 1) == "-"
		-- ssh takes its own flags after the host too, and one of them runs a
		-- program here.
		or string.sub(words[3], 1, 1) == "-"
	then
		return false
	end
	local found = followed(table.concat(words, " ", 3))
	if found == nil then
		return false
	end
	for _, inner in found.commands do
		if found.dynamic[inner] or SENDS[M.program(inner)] or inner[1] == "ssh" then
			return false
		elseif has_rule(inner[1]) then
			if not known_to_look(inner) or personal(inner) then
				return false
			end
		elseif not may_look(inner) then
			return false
		end
	end
	return true
end

--- Whether `line`, of an agent that only looks, is for the decision model to
--- judge: it can be followed, isn't risky, and has a program Greed doesn't
--- know, or a file elsewhere that isn't someone's own. What Greed knows has
--- to look by its own rules (`looks`, with `inside` and `more`). With nobody
--- there (`alone`) it's only asked about a few programs.
function M.judgeable(
	line: string,
	inside: (path: string) -> boolean,
	more: More?,
	alone: boolean?
): boolean
	local found = followed(line)
	-- A comment is only there to talk the model round.
	if found == nil or string.find(" " .. line, "[%s;|&(]#") then
		return false
	end
	local any, moves = false, false
	for _, words in found.commands do
		local name = M.program(words)
		if found.dynamic[words] then
			return false
		elseif has_rule(words[1]) then
			if not known_to_look(words, more) then
				return false
			elseif not stays(words, inside) then
				if
					alone
					or words[1] == "cd"
					or words[1] == "git"
					or words[1] == "jj"
					or BUILDS[words[1]]
					or personal(words)
				then
					return false
				end
				any = true
			end
			moves = moves or words[1] == "cd"
		elseif name == "ssh" then
			if alone or not ssh_tells(words) then
				return false
			end
			any = true
		elseif
			not may_look(words)
			or (alone and (not JUDGED_ALONE[name] or has_any(words, { "://", "^@", "=@" })))
		then
			return false
		else
			any = true
		end
	end
	return any and not moves
end

-- The rules for programs no plugin knows better.

M.rule("rm", function(words)
	return if M.has_flag(words, { "-r", "-R", "-f", "--recursive", "--force" })
		then "deletes files without asking"
		else "deletes files"
end)

for _, program in { "dd", "mkfs", "shutdown", "reboot", "halt", "poweroff" } do
	M.rule(program, function()
		return `changes the machine itself ({program})`
	end)
end

for _, program in { "chmod", "chown" } do
	M.rule(program, function(words)
		return if M.has_flag(words, { "-R", "--recursive" })
			then `changes who may use every file under a folder`
			else nil
	end)
end

M.rule("kill", function()
	return "stops a program"
end)
M.rule("pkill", function()
	return "stops programs by name"
end)
M.rule("killall", function()
	return "stops programs by name"
end)

-- What makes `find` run something.
local FIND_RUNS = { "-exec", "-execdir", "-ok", "-okdir" }

M.rule("find", function(words)
	for i, word in words do
		if word == "-delete" or (word == "rm" and table.find(FIND_RUNS, words[i - 1])) then
			return "deletes the files it finds"
		end
	end
	return nil
end)

-- Git's and jj's flags before the command that take a value.
local GIT_VALUED: { [string]: boolean } = {
	["-C"] = true,
	["-c"] = true,
	["--git-dir"] = true,
	["--work-tree"] = true,
	["--namespace"] = true,
}
local JJ_VALUED: { [string]: boolean } = {
	["-R"] = true,
	["--repository"] = true,
	["--at-op"] = true,
	["--at-operation"] = true,
	["--color"] = true,
	["--config"] = true,
	["--config-file"] = true,
}

M.rule("git", function(words)
	local command = subcommand(words, GIT_VALUED)[1]
	if command == "push" then
		if M.has_flag(words, { "-f", "--force", "--force-with-lease", "--delete", "-d" }) then
			return "pushes over or deletes what's on a remote"
		end
		return "sends commits to a remote"
	elseif command == "reset" and M.has_flag(words, { "--hard" }) then
		return "throws away changes"
	elseif command == "clean" then
		return "deletes files git doesn't track"
	elseif command == "branch" and M.has_flag(words, { "-D" }) then
		return "deletes a branch, merged or not"
	elseif command == "checkout" and table.find(words, "--") then
		return "throws away changes to files"
	elseif command == "restore" then
		return "throws away changes to files"
	end
	return nil
end)

M.rule("jj", function(words)
	local rest = subcommand(words, JJ_VALUED)
	local command, second = rest[1], M.args(rest)[1]
	if command == "git" and second == "push" then
		return "sends changes to a remote"
	elseif command == "abandon" then
		return "abandons changes"
	elseif command == "op" and (second == "restore" or second == "abandon") then
		return "rewinds the repository's history"
	end
	return nil
end)

-- The HTTP methods that change something.
local CHANGING: { [string]: boolean } = { POST = true, PUT = true, PATCH = true, DELETE = true }

M.rule("curl", function(words)
	for i, word in words do
		-- `-X POST`, `-XPOST`, `-sXPOST`.
		local method = string.match(word, "^%-%-request=(.+)$")
			or string.match(word, "^%-%a*X(%a*)$")
		if word == "--request" or method == "" then
			method = words[i + 1]
		end
		if method and CHANGING[string.upper(method)] then
			return `sends a {string.upper(method)} request`
		elseif string.match(word, "^%-[sSkLivfg]*[dFT]") then
			-- With what it sends in the same word too: `-d@file`.
			return "sends data in a request"
		end
	end
	if
		M.has_flag(words, {
			"--data",
			"--data-raw",
			"--data-binary",
			"--data-urlencode",
			"--json",
			"--form",
			"--upload-file",
		})
	then
		return "sends data in a request"
	end
	return nil
end)

for _, program in { "http", "https", "xh" } do
	M.rule(program, function(words)
		local method = M.args(words)[1]
		return if method and CHANGING[string.upper(method)]
			then `sends a {string.upper(method)} request`
			else nil
	end)
end

-- The helm commands that change a cluster.
local HELM_CHANGES: { [string]: boolean } =
	{ install = true, upgrade = true, uninstall = true, delete = true, rollback = true }

M.rule("helm", function(words)
	local command = M.args(words)[1]
	return if command and HELM_CHANGES[command] then `changes a cluster (helm {command})` else nil
end)

for _, program in { "terraform", "tofu" } do
	M.rule(program, function(words)
		local args = M.args(words)
		local command = args[1]
		if
			command == "apply"
			or command == "destroy"
			or command == "import"
			or command == "taint"
		then
			return `changes real infrastructure ({program} {command})`
		elseif command == "state" and args[2] ~= "list" and args[2] ~= "show" then
			return `changes {program}'s state`
		end
		return nil
	end)
end

-- The safe commands of programs no plugin knows better.

for _, program in
	{
		"ls",
		"cat",
		"head",
		"tail",
		"wc",
		"grep",
		"egrep",
		"fgrep",
		"pwd",
		"cd",
		"echo",
		"which",
		"type",
		"stat",
		"du",
		"df",
		"diff",
		"cmp",
		"cut",
		"tr",
		"column",
		"nl",
		"basename",
		"dirname",
		"realpath",
		"readlink",
		"uname",
		"whoami",
		"id",
		"true",
		"false",
		"seq",
		"jq",
		"tokei",
		"ps",
		"tac",
	}
do
	M.safe_when(program)
end

-- Those that only look but for a few flags: running a program, writing a
-- file or setting something.
local BUT_FOR: { [string]: { short: string, long: { string } } } = {
	fd = { short = "xX", long = { "exec", "exec-batch" } },
	rg = { short = "", long = { "pre", "hostname-bin" } },
	ag = { short = "", long = { "pager" } },
	tree = { short = "oR", long = { "output" } },
	file = { short = "C", long = { "compile" } },
	sort = { short = "o", long = { "output", "compress-program" } },
}
for program, more in BUT_FOR do
	M.safe_when(program, function(words)
		return not M.does_more(words, more.short, more.long)
	end)
end

M.safe_when("bat", function(words)
	return not table.find(words, "cache")
		and not M.does_more(words, "", { "pager", "generate-config-file" })
end)

-- With `-v` these take a variable's name, and run what's in its `x[$(...)]`.
M.safe_when("printf", function(words)
	return string.match(words[2] or "", "^%-v") == nil
end)
for _, program in { "test", "[" } do
	M.safe_when(program, function(words)
		return not table.find(words, "-v")
	end)
end

-- A second file is where uniq writes, and `a*` can be two.
M.safe_when("uniq", function(words)
	local files = 0
	for i = 2, #words do
		local word = words[i]
		if word == "--" or string.find(word, "[*?%[]") then
			return false
		elseif word == "-" or string.sub(word, 1, 1) ~= "-" then
			files += 1
		end
	end
	return files <= 1
end)

-- `date` shows a time, unless it's given one to set.
M.safe_when("date", function(words)
	for i = 2, #words do
		local shows = string.match(words[i], "^[%+%-]") or string.match(words[i - 1], "^%-[dr]$")
		if not shows then
			return false
		end
	end
	return not M.does_more(words, "s", { "set" })
end)

M.safe_when("hostname", function(words)
	return #M.args(words) == 0 and not M.does_more(words, "Fb", { "file", "boot" })
end)

-- Whether an awk program sends a print into a file or a command: a `>`
-- or `|` (not `||`) in a print statement, outside parentheses and
-- strings, where awk reads it as a comparison or text instead. A statement
-- it can't follow counts as one.
local function awk_redirects(program: string): boolean
	local at = 1
	while true do
		local start, stop = string.find(program, "print", at, true)
		if start == nil or stop == nil then
			return false
		end
		local depth, quoted, i, last = 0, false, stop + 1, ""
		while i <= #program do
			local ch = string.sub(program, i, i)
			-- A statement goes on past a line ending in one of these.
			local goes_on = last ~= "" and string.find(",&|?:\\", last, 1, true) ~= nil
			if not string.find(ch, "%s") then
				last = ch
			end
			if quoted then
				if ch == "\\" then
					i += 1
				elseif ch == '"' then
					quoted = false
				end
			elseif ch == '"' then
				quoted = true
			elseif ch == "#" then
				-- A comment, with quotes that aren't.
				return true
			elseif ch == "/" then
				-- What's up to the next `/` may be a pattern, where quotes and
				-- brackets are only text.
				local inside, ends = string.match(program, "^/([^/\n]*)(/?)", i)
				if
					inside
					and (
						string.find(inside, "\\", 1, true)
						or (ends == "/" and string.find(inside, '["(){};#%[]'))
					)
				then
					return true
				end
			elseif ch == "(" then
				depth += 1
			elseif ch == ")" then
				depth -= 1
			elseif ch == ";" or ch == "}" or ch == "{" or (ch == "\n" and not goes_on) then
				break
			elseif depth <= 0 and ch == ">" then
				return true
			elseif depth <= 0 and ch == "|" then
				if string.sub(program, i + 1, i + 1) ~= "|" then
					return true
				end
				i += 1
			end
			i += 1
		end
		at = stop + 1
	end
end

-- awk reads unless its program writes or pipes (`awk_redirects`), runs
-- something (`system`, `getline` from a command) or comes from a file
-- Greed can't see (`-f`).
M.safe_when("awk", function(words)
	for i = 2, #words do
		local word = words[i]
		-- gawk's other flags run programs' files, load code and write files.
		local flag = string.match(word, "^%-.") ~= nil
		if
			(flag and not string.match(word, "^%-[Fv]"))
			or string.find(word, "@")
			or string.find(word, "system")
			or string.find(word, "getline")
			or awk_redirects(word)
		then
			return false
		end
	end
	return true
end)

-- sed prints unless it edits in place (`-i`), its script comes from a file
-- it can't see (`-f`), or the script writes or runs something.
M.safe_when("sed", function(words)
	local scripts: { string } = {}
	local first: string? = nil
	local i = 2
	while i <= #words do
		local word = words[i]
		if word == "-e" or word == "--expression" then
			i += 1
			table.insert(scripts, words[i] or "")
		elseif string.sub(word, 1, 1) == "-" then
			if not string.match(word, "^%-[nErsuz]+$") then
				return false
			end
		else
			first = first or word
		end
		i += 1
	end
	if #scripts == 0 and first then
		table.insert(scripts, first)
	end
	for _, script in scripts do
		if not shell_line.sed_prints(script) then
			return false
		end
	end
	return #scripts > 0
end)

-- sqlite3's flags that only change how results look.
local SQLITE_SHOWS: { [string]: boolean } = {
	["-readonly"] = true,
	["-header"] = true,
	["-noheader"] = true,
	["-column"] = true,
	["-csv"] = true,
	["-json"] = true,
	["-box"] = true,
	["-line"] = true,
	["-list"] = true,
	["-markdown"] = true,
	["-table"] = true,
	["-separator"] = true,
}

-- sqlite3's dot commands that only look.
local SQLITE_LOOKS: { [string]: boolean } = {
	[".schema"] = true,
	[".tables"] = true,
	[".indexes"] = true,
	[".indices"] = true,
	[".fullschema"] = true,
	[".dbinfo"] = true,
}

-- Words in SQL that change the database, write files or load code.
local SQL_WRITES: { string } = {
	"insert",
	"update",
	"delete",
	"replace",
	"create",
	"drop",
	"alter",
	"attach",
	"detach",
	"vacuum",
	"reindex",
	"pragma",
	"writefile",
	"load_extension",
	"edit",
}

-- Whether `sql`, a dot command or SQL statements, only looks.
local function sqlite_looks(sql: string): boolean
	if string.sub(sql, 1, 1) == "." then
		return SQLITE_LOOKS[string.match(sql, "^(%S+)") or ""] == true
			and not string.find(sql, "\n")
	end
	local lower = string.lower(sql)
	for statement in string.gmatch(lower, "[^;]+") do
		local first = string.match(statement, "^%s*(%a+)")
		if first and first ~= "select" and first ~= "with" and first ~= "explain" then
			return false
		end
	end
	for _, word in SQL_WRITES do
		if string.find(lower, `%f[%w_]{word}%f[^%w_]`) then
			return false
		end
	end
	return true
end

-- A database's file and what to run on it, each word on its own: safe when
-- every flag only changes the look, and what runs only reads (nothing to
-- run means sqlite3 reads it from its input, so not that either).
M.safe_when("sqlite3", function(words)
	local others: { string } = {}
	local i = 2
	while i <= #words do
		local word = words[i]
		if string.sub(word, 1, 1) ~= "-" then
			table.insert(others, word)
		elseif not SQLITE_SHOWS[word] then
			return false
		elseif word == "-separator" then
			i += 1
		end
		i += 1
	end
	for n = 2, #others do
		if not sqlite_looks(others[n]) then
			return false
		end
	end
	return #others > 1
end)

-- What makes `find` change things or write files.
local FIND_ACTS: { [string]: boolean } = {
	["-delete"] = true,
	["-exec"] = true,
	["-execdir"] = true,
	["-ok"] = true,
	["-okdir"] = true,
	["-fprint"] = true,
	["-fprint0"] = true,
	["-fprintf"] = true,
	["-fls"] = true,
}

M.safe_when("find", function(words)
	for _, word in words do
		if FIND_ACTS[word] then
			return false
		end
	end
	return true
end)

-- The git commands that only look.
local GIT_LOOKS: { [string]: boolean } = {
	status = true,
	log = true,
	diff = true,
	show = true,
	blame = true,
	["rev-parse"] = true,
	["ls-files"] = true,
	["ls-tree"] = true,
	grep = true,
	describe = true,
	shortlog = true,
	["cat-file"] = true,
	["merge-base"] = true,
}

-- Git's flags before the command that change nothing it runs.
local GIT_FLAGS: { [string]: boolean } = { ["--no-pager"] = true, ["-P"] = true, ["-C"] = true }

-- The flags `git branch`, `git tag` and `git remote` list with.
local GIT_LISTS: { [string]: boolean } = {
	["-a"] = true,
	["-r"] = true,
	["-v"] = true,
	["-vv"] = true,
	["-l"] = true,
	["-n"] = true,
	["--all"] = true,
	["--list"] = true,
	["--remotes"] = true,
	["--verbose"] = true,
	["--show-current"] = true,
}

M.safe_when("git", function(words)
	local rest = subcommand(words, GIT_VALUED, GIT_FLAGS)
	local command, second = rest[1], rest[2]
	if
		M.does_more(
			rest,
			if command == "grep" then "O" else "",
			{ "output", "open-files-in-pager", "ext-diff" }
		)
	then
		return false
	end
	if command and GIT_LOOKS[command] then
		return true
	elseif command == "branch" or command == "tag" or command == "remote" then
		-- Listing, without a name to make, rename or delete.
		for n = 2, #rest do
			if not GIT_LISTS[rest[n]] then
				return false
			end
		end
		return true
	elseif command == "stash" then
		return second == "list" or second == "show"
	elseif command == "reflog" then
		return second == nil or second == "show" or string.sub(second, 1, 1) == "-"
	end
	return command == "config" and (second == "--get" or second == "--list" or second == "-l")
end)

-- The jj commands that only look.
local JJ_LOOKS: { [string]: boolean } = {
	log = true,
	status = true,
	st = true,
	diff = true,
	show = true,
	evolog = true,
	obslog = true,
	root = true,
	help = true,
}

-- jj's commands with a second word that only look: `jj op log`.
local JJ_LOOKS_IN: { [string]: { [string]: boolean } } = {
	op = { log = true, show = true },
	file = { show = true, list = true, annotate = true },
	bookmark = { list = true },
	workspace = { list = true, root = true },
	config = { get = true, list = true },
}

-- jj's flags before the command that change nothing it runs.
local JJ_FLAGS: { [string]: boolean } = {
	["-R"] = true,
	["--repository"] = true,
	["--no-pager"] = true,
	["--ignore-working-copy"] = true,
	["--quiet"] = true,
}

M.safe_when("jj", function(words)
	local rest = subcommand(words, JJ_VALUED, JJ_FLAGS)
	local command = rest[1]
	if command == nil then
		return false
	end
	-- A config or a diff tool of its own can run any program.
	if M.has_flag(words, { "--config", "--config-file", "--config-toml", "--tool" }) then
		return false
	end
	local inner = JJ_LOOKS_IN[command]
	return JJ_LOOKS[command] == true or (inner ~= nil and inner[rest[2] or ""] == true)
end)

-- The cargo commands that build, test or look, in the project.
local CARGO_BUILDS: { [string]: boolean } = {
	check = true,
	build = true,
	test = true,
	clippy = true,
	tree = true,
	metadata = true,
	doc = true,
	bench = true,
	version = true,
}

-- cargo's flags before the command that change nothing it runs.
local CARGO_FLAGS: { [string]: boolean } = {
	["-q"] = true,
	["--quiet"] = true,
	["-v"] = true,
	["--verbose"] = true,
	["--offline"] = true,
	["--locked"] = true,
	["--frozen"] = true,
}

M.safe_when("cargo", function(words)
	local rest = subcommand(words, {}, CARGO_FLAGS)
	local command = rest[1]
	if command == "fmt" then
		return M.has_flag(rest, { "--check" })
	end
	return command ~= nil
		and CARGO_BUILDS[command] == true
		and not M.has_flag(words, { "--fix", "--allow-dirty", "--config", "--open" })
end)

-- The go commands that build, test or look.
local GO_BUILDS: { [string]: boolean } =
	{ build = true, test = true, vet = true, list = true, env = true, version = true }

-- go's flags that run a program, write a file or keep a setting. The tests'
-- own (`-test.trace`) go by `test`.
local GO_ACTS: { [string]: boolean } = {
	o = true,
	w = true,
	u = true,
	c = true,
	exec = true,
	toolexec = true,
	vettool = true,
	overlay = true,
	fix = true,
	fuzz = true,
	trace = true,
	outputdir = true,
	coverprofile = true,
	cpuprofile = true,
	memprofile = true,
	blockprofile = true,
	mutexprofile = true,
	test = true,
	ldflags = true,
	gcflags = true,
	asmflags = true,
	gccgoflags = true,
}

M.safe_when("go", function(words)
	for _, word in words do
		-- `go test some.where/x@latest` fetches and runs that.
		if string.find(word, "@", 1, true) then
			return false
		elseif GO_ACTS[string.match(word, "^%-%-?(%w+)") or ""] then
			return false
		end
	end
	local command = subcommand(words, {}, {})[1]
	return command ~= nil and GO_BUILDS[command] == true
end)

return M
