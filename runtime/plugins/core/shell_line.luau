-- Reading a command line the way sh does, as far as telling what it runs:
-- its commands, each as its words, with quotes, escapes, comments and
-- substitutions worked out. What it can't follow it says so (`unsure`), so
-- a line that hides what it runs is never taken for a harmless one.

local M = {}

--- A line, read. `commands` are those of each pipeline, list and
--- substitution, by their words, quotes taken off.
export type Line = {
	commands: { { string } },
	--- The commands with words only the shell knows: from a variable, a
	--- substitution, braces or a `*`.
	dynamic: { [{ string }]: boolean },
	--- Something goes into a file.
	writes: boolean,
	--- It may read files its words don't name: from `<`, or a word only the
	--- shell knows (a `*` only gives names in a folder that's there to see).
	expands: boolean,
	--- It has something this can't follow, like a here-document.
	unsure: boolean,
}

-- A number at the end, as a word of its own, not quoted: `2` in `ls 2`.
local BARE_NUMBER = "%f[^ \t\n;|&()<>%z]%d+$"

-- Where the `)` closing a substitution is, whose inside starts at `from`.
local function closing(line: string, from: number): number?
	local i, quoted = from, false
	local depth = 1
	while i <= #line do
		local ch = string.sub(line, i, i)
		if ch == "\\" then
			i += 1
		elseif ch == '"' then
			quoted = not quoted
		elseif quoted then
			if ch == "$" and string.sub(line, i + 1, i + 1) == "(" then
				local stop = closing(line, i + 2)
				if stop == nil then
					return nil
				end
				i = stop
			end
		elseif ch == "'" then
			local stop = string.find(line, "'", i + 1, true)
			if stop == nil then
				return nil
			end
			i = stop
		elseif ch == "(" then
			depth += 1
		elseif ch == ")" then
			depth -= 1
			if depth == 0 then
				return i
			end
		end
		i += 1
	end
	return nil
end

-- Reads `line` into `out`.
local function scan(line: string, out: Line)
	local words: { string } = {}
	local word: { string }? = nil
	-- The next word is a redirection's file, not one of the command's.
	local redirecting = false

	local function add(text: string)
		local w = word or {}
		word = w
		table.insert(w, text)
	end
	local function end_word()
		if word then
			if not redirecting then
				table.insert(words, table.concat(word))
			end
			redirecting = false
			word = nil
		end
	end
	-- Ends the word before the redirection at `i`. A bare number there
	-- (`2>`) says what's redirected, and isn't an argument.
	local function start_redirection(i: number)
		if
			word
			and string.match(table.concat(word), "^%d+$")
			and string.find(string.sub(line, 1, i - 1), BARE_NUMBER)
		then
			word = nil
		end
		end_word()
	end
	local function end_command()
		end_word()
		redirecting = false
		if #words > 0 then
			table.insert(out.commands, words)
		end
		words = {}
	end
	-- A word that only the shell knows.
	local function unknown()
		out.dynamic[words] = true
		out.expands = true
	end
	-- `$` at `i`, outside a substitution: a variable, or itself.
	local function dollar(i: number)
		local rest = string.sub(line, i + 1)
		if string.match(rest, "^[%w_@*#?!$%-{]") then
			unknown()
			-- `${x:-$(...)}` and the like can hold anything.
			if string.sub(rest, 1, 1) == "{" and not string.match(rest, "^{[%w_]+}") then
				out.unsure = true
			end
		elseif string.sub(rest, 1, 1) == "[" then
			-- Arithmetic, which runs what's in a variable's `x[$(...)]`.
			out.unsure = true
		end
		add("$")
	end
	-- The command in backticks from `i`, just past the first. Returns where
	-- it ends: at the next backtick, in quotes or a comment too.
	local function backticks(i: number): number
		local stop = string.find(line, "`", i, true)
		local inner = string.sub(line, i, (stop or #line + 1) - 1)
		-- An escaped backtick doesn't end it.
		if stop == nil or string.find(inner, "\\", 1, true) then
			out.unsure = true
		end
		unknown()
		add("$(")
		scan(inner, out)
		return stop or #line
	end
	-- The quoted text from `i`, just past the `"`. Returns where it ends.
	local function double_quoted(i: number): number
		add("")
		while i <= #line do
			local ch, after = string.sub(line, i, i), string.sub(line, i + 1, i + 1)
			if ch == '"' then
				return i
			elseif ch == "\\" then
				if after ~= "" and string.find('$`"\\', after, 1, true) then
					add(after)
					i += 1
				elseif after == "\n" then
					i += 1
				else
					add(ch)
				end
			elseif ch == "`" then
				i = backticks(i + 1)
			elseif ch == "$" and after == "(" then
				local stop = closing(line, i + 2)
				if stop == nil then
					break
				end
				local inner = string.sub(line, i + 2, stop - 1)
				-- A comment may end it elsewhere, and `$((` is arithmetic.
				if string.find(inner, "#", 1, true) or string.sub(inner, 1, 1) == "(" then
					out.unsure = true
				end
				unknown()
				add("$(")
				scan(inner, out)
				i = stop
			elseif ch == "$" then
				dollar(i)
			else
				add(ch)
			end
			i += 1
		end
		out.unsure = true
		return #line
	end

	local i = 1
	while i <= #line do
		local ch, after = string.sub(line, i, i), string.sub(line, i + 1, i + 1)
		if ch == "\\" then
			if after ~= "\n" then
				add(after)
			end
			i += 1
		elseif ch == "'" then
			local stop = string.find(line, "'", i + 1, true)
			if stop == nil then
				out.unsure = true
				stop = #line + 1
			end
			add(string.sub(line, i + 1, stop :: number - 1))
			i = stop :: number
		elseif ch == '"' then
			i = double_quoted(i + 1)
		elseif ch == " " or ch == "\t" then
			end_word()
		elseif ch == "#" and word == nil then
			local stop = string.find(line, "\n", i, true)
			i = (stop or #line + 1) - 1
		elseif ch == "`" then
			i = backticks(i + 1)
		elseif ch == "$" and after == "(" then
			unknown()
			add("$(")
			end_command()
		elseif ch == "$" and (after == "'" or after == '"') then
			-- Quotes with escapes of their own.
			out.unsure = true
		elseif ch == "$" then
			dollar(i)
		elseif ch == "&" and after == ">" then
			-- `&>` redirects, and the `>` says where to.
			end_word()
		elseif ch == ">" then
			start_redirection(i)
			local rest = string.sub(line, i + 1)
			local target = string.match(rest, "^&%d+%f[ \t\n;|&()<>%z]")
				or string.match(rest, "^>?[ \t]*/dev/null%f[ \t\n;|&()<>%z]")
			if target then
				i += #target
			else
				out.writes = true
				redirecting = true
				-- `>>`, `>&` and `>|` go into a file: no command ends here.
				if string.find(after, "[>&|]") then
					i += 1
				end
			end
		elseif ch == "<" and after == "(" then
			-- `<(...)` is a word: the name of a file with what it prints.
			unknown()
			add(ch)
		elseif ch == "<" then
			start_redirection(i)
			out.expands = true
			redirecting = true
			if after == "<" then
				out.unsure = true
			elseif after == "&" then
				i += 1
			end
		elseif string.find("|&;\n()", ch, 1, true) then
			-- `((` is arithmetic, where quotes and `#` mean something else, and
			-- `ls()` gives a name to other commands.
			if string.match(line, "^%(%s*[()]", i) then
				out.unsure = true
			end
			end_command()
		else
			if ch == "{" and after ~= "" and not string.find(after, "%s") then
				-- Braces that make words, like `{a,b}`.
				unknown()
			elseif string.find("*?[", ch, 1, true) then
				local so_far = if word then table.concat(word) else ""
				local alone = ch == "[" and (after == "" or string.find(after, "%s") ~= nil)
				if string.match(so_far, "^%-") or (so_far == "" and not alone) then
					-- A file's name can be a flag: `*` where one is called `-o`.
					out.dynamic[words] = true
				elseif string.sub(so_far, -1) == "." then
					-- `.?` can be `..`.
					out.expands = true
				end
			end
			add(ch)
		end
		i += 1
	end
	end_command()
end

--- Reads the command line `line`.
function M.read(line: string): Line
	local out: Line = {
		commands = {},
		dynamic = {},
		writes = false,
		expands = false,
		-- A line going on in the next can split what's read here as one, like
		-- the two characters of `$(`, unless it does so after a blank.
		unsure = string.find(line, "[^ \t]\\\n") ~= nil,
	}
	scan(line, out)
	return out
end

-- The sed commands that take nothing and only change what's printed.
local SED_PLAIN = "[pPdDqQ=nNhHgGxl]"

--- Whether the sed script `script` only prints: no `w`, `r` or `e`, as a
--- command or after an `s`. One it can't follow doesn't.
function M.sed_prints(script: string): boolean
	local i = 1
	local function skip(pattern: string)
		local _, stop = string.find(script, pattern, i)
		i = (stop or i - 1) + 1
	end
	-- Past a set like `[^a-z[:digit:]]`, from `i`, just past its `[`. One
	-- with `ends` in it isn't followed, as seds differ on whether it ends
	-- there; nor are the rarer `[.` and `[=`.
	local function past_set(ends: string): boolean
		skip("^%^?%]?")
		while i <= #script do
			local ch = string.sub(script, i, i)
			if ends ~= ":" and string.match(script, "^%[:%a+:%]", i) then
				skip("^%[:%a+:%]")
			elseif
				ch == "\\"
				or ch == "\n"
				or ch == ends
				or string.match(script, "^%[[.=:]", i)
			then
				return false
			else
				i += 1
				if ch == "]" then
					return true
				end
			end
		end
		return false
	end
	-- Past text up to an unescaped `ends`, from `i`; false without one. Only
	-- a `pattern` has sets.
	local function past(ends: string, pattern: boolean): boolean
		while i <= #script do
			local ch = string.sub(script, i, i)
			i += 1
			if ch == "\\" then
				i += 1
			elseif ch == "\n" then
				return false
			elseif ch == ends then
				return true
			elseif ch == "[" and pattern then
				if not past_set(ends) then
					return false
				end
			end
		end
		return false
	end
	while true do
		skip("^[%s;{}]+")
		if i > #script then
			return true
		end
		-- The lines it's for: `3`, `$`, `/x/`, `2,5`, `/a/,/b/!`.
		while string.match(script, "^[%d$/,!~+%s]", i) do
			local ch = string.sub(script, i, i)
			i += 1
			if ch == "/" then
				if not past("/", true) then
					return false
				end
				skip("^I")
			end
		end
		local command = string.sub(script, i, i)
		i += 1
		if command == "s" or command == "y" then
			local ends = string.sub(script, i, i)
			i += 1
			if
				ends == ""
				or string.find(ends, "[%w%s\\%[%]]")
				or not past(ends, command == "s")
				or not past(ends, false)
			then
				return false
			end
			if command == "s" then
				skip("^[gpiI%d]+")
			end
		elseif command == "{" then
			continue
		elseif string.match(command, SED_PLAIN) then
			skip("^ ?%d+")
		else
			return false
		end
		if not string.match(script, "^%s*[;}\n]", i) and not string.match(script, "^%s*$", i) then
			return false
		end
	end
end

return M
