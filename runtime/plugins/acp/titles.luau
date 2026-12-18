--- Names sessions after what they're about: once a turn ends, a small
--- model reads what was asked and answered and writes a short title.
--- A name you give a session always wins over it.
local greed = require("@greed")
local core = require("@core")
local models = require("@models")
local session = require("./session")

type Session = session.Session

local M = {}

M.ROLE = "titles"
models.fallback(M.ROLE, "fast", "naming agent sessions after what they're about")

greed.option.define({
	name = "agent-titles",
	doc = "Have a small model name each agent session after what it's about once its first turn "
		.. "ends; a name you give it wins",
	default = true,
})

local SYSTEM = "Write a title of at most six words for this conversation between a person "
	.. "and a coding agent, saying what it's about. Answer with the title alone, "
	.. "without quotes or a full stop."

-- How much of the conversation the model reads.
local MOST = 4000

-- The sessions a title was asked for: once is enough. Kept only while
-- the session is.
local asked: { [Session]: boolean } = setmetatable({}, { __mode = "k" }) :: any

-- What was said in `s` so far, at most `MOST` bytes, nil before an answer.
local function said(s: Session): string?
	local parts: { string } = {}
	local answered = false
	for _, e in s.entries do
		if (e.kind == "user" or e.kind == "agent") and e.text then
			answered = answered or e.kind == "agent"
			table.insert(parts, `{if e.kind == "user" then "Person" else "Agent"}: {e.text}`)
		end
	end
	return if answered then string.sub(table.concat(parts, "\n\n"), 1, MOST) else nil
end

-- The first line of `answer`, without quotes and a full stop around it.
local function cleaned(answer: string): string
	local line = string.match(models.unfenced(answer), "^%s*([^\n]*)") or ""
	line = string.gsub(core.text.trim(line), "^[\"'`*]+", "")
	line = string.gsub(line, "[\"'`*.]+$", "")
	return core.text.clip(core.text.trim(line), 60)
end

--- Asks for a title for `s` when it has none and none was asked for yet;
--- `done` runs once it's set as `s.about`.
function M.name(s: Session, done: () -> ())
	if s.named or s.about or asked[s] or greed.option.get("agent-titles") == false then
		return
	end
	local text = said(s)
	if text == nil then
		return
	end
	asked[s] = true
	greed.spawn(function()
		local answer = models.ask(M.ROLE, {
			system = SYSTEM,
			messages = { { role = "user", content = text } },
			max_tokens = 30,
		})
		local title = if answer then cleaned(answer) else ""
		if title ~= "" and s.named == nil then
			s.about = title
			done()
		end
	end)
end

return M
