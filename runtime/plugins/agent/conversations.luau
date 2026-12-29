-- Conversations with agents, followed and talked to from elsewhere: a phone
-- through the hub, or a script. Methods on the session socket, which `greed
-- ctl follow` and `greed ctl call` reach, and only you may use them
-- (`greed ctl` from your shell); agents connected over MCP can't.
--
--   agent/follow {id, last?}           the transcript now (or its `last`
--                                      entries at most), then
--                                      `agent/changed` as it changes
--   agent/entries {id, before, last}   at most `last` entries before the one
--                                      at `before`, and where they start
--   agent/file {id, name, data, file?, from?}
--                                      a file for a message, a piece at a
--                                      time as base64: the first gives the
--                                      `file` the next ones name, `from`
--                                      being the bytes sent before (`size`)
--   agent/send {id, text, images?, files?}
--                                      a message, as you'd type it, with
--                                      images (PNG, JPEG or GIF) as base64
--                                      and files sent before
--   agent/image {id, image}            an image of the transcript, by its
--                                      id: its `data` as base64 and `type`
--   agent/answer {id, question, option, note?, confirmed?}
--                                      answers the question it waits on,
--                                      `question` being its id; allowing a
--                                      `firm` one takes `confirmed`
--   agent/stop {id}                    ends what it's doing
--   agent/unqueue {id}                 takes back your messages it hasn't
--                                      got yet: their `text`, as one
--   agent/choices {id, name, path?}    what its slash command `name` takes:
--                                      `choices` ({ { value, label, doc,
--                                      now, more, when } }), `about`, `typed`
--                                      and `why`; `path` the choices with
--                                      `more` picked on the way
--   agent/choose {id, name, path}      picks the last of `path`; its `id` is
--                                      the conversation to go on in, when
--                                      that's another, as after /resume
--
-- Each kind of agent provides its conversations by the prefix of its id:
-- Greed's own and ACP agents (`agent-session:3`, the acp plugin), agents in
-- terminals (`terminal:12`). A transcript goes as entries, each a table:
-- `kind` ("user", "agent", "thought", "tool", "plan", "permission",
-- "note") and `text`, `open`, `tool` ({ title, kind, command,
-- description, status, detail, output, cut }), `items`, `permission`
-- ({ id, title, kind, command, url, preview, locations, always (what an
-- answer for good allows), firm, options = { { id, name, kind } } }),
-- `chosen`, `doc` ({ name, title }, a doc the tool call wrote, which
-- `doc/read` gives) and `images` ({ { id, width, height, loading } }, not ready yet
-- while `loading`). A change sends the entries from the first that changed
-- (`from`, counted from 1) to the end, so a streamed answer costs its own
-- entry and not the whole transcript.

local greed = require("@greed")
local core = require("@core")
local registry = require("./registry")

local M = {}

--- An answer to a question: the question's id, the option picked, what to do
--- instead with a rejection, and whether you said twice that you allow it.
export type Answer = {
	question: string,
	option: string,
	note: string?,
	confirmed: boolean?,
}

--- A file sent for a message (`agent/file`): where it's kept, what it was
--- called where it came from and its size in bytes.
export type File = { path: string, name: string, size: number }

--- One conversation: how many entries it has, those from one to another
--- (all of them without), and its state now (`id`, `name`,
--- `agent`, `status`, `doing`, ...; `images` when it takes and shows them,
--- `files` when it takes those),
--- and sending to it and answering it.
--- `send` gives nil once it's on its way, else why not; `answer` nil once the
--- question it names got its answer, else why not. `stop`, where it can, stops what
--- it does now, and `image`, where it has them, gives an image's bytes, or
--- nil and why not. `choices`, where its slash commands take some, lists
--- those of one after the ones picked in `path`, nil when there are none, and
--- `choose` picks the last of `path`, giving why not when it can't, or else
--- the id of the conversation to go on in when that's another.
export type Conversation = {
	count: () -> number,
	entries: (from: number?, to: number?) -> { { [string]: any } },
	about: () -> { [string]: any },
	send: (text: string, images: { string }?, files: { File }?) -> string?,
	answer: (answer: Answer) -> string?,
	stop: (() -> ())?,
	unqueue: (() -> string?)?,
	image: ((id: string) -> (string?, string?))?,
	choices: ((name: string, path: { string }) -> { [string]: any }?)?,
	choose: ((name: string, path: { string }) -> (string?, string?))?,
}

--- The most of a tool's output that goes along, in bytes, from its end.
M.OUTPUT = 8000

--- A tool call's output as it goes along: its last `M.OUTPUT` bytes, and
--- whether some were cut.
function M.output(text: string): (string, boolean)
	if #text <= M.OUTPUT then
		return text, false
	end
	return core.text.ending(text, M.OUTPUT), true
end

--- What finds the conversation an id names, for one kind of agent.
export type Provider = (id: string) -> Conversation?

-- The providers, by the prefix of the ids they know ("terminal").
local providers: { [string]: Provider } = {}

--- Provides the conversations whose ids start with `prefix` and a colon.
--- It goes when the plugin that added it does.
function M.provide(prefix: string, provider: Provider)
	greed.plugin.cleanup(core.registry.set(providers, prefix, provider))
end

--- The conversation `id` names, or an error saying there's none.
function M.find(id: any): Conversation
	local prefix = if type(id) == "string" then string.match(id, "^([%w%-]+):") else nil
	local provider = if prefix then providers[prefix] else nil
	local found = if provider then provider(id) else nil
	if found == nil then
		error(`no agent {tostring(id)} here`)
	end
	return found
end

-- Whether a transcript entry may still change: a tool call running, a
-- question not answered, a thought coming in, an image not read yet.
local function live(entry: { [string]: any }): boolean
	local tool = entry.tool
	if tool and tool.status ~= "completed" and tool.status ~= "failed" then
		return true
	end
	for _, image in entry.images or {} do
		if image.loading then
			return true
		end
	end
	return (entry.permission ~= nil and entry.chosen == nil) or entry.open == true
end

--- What a follower was sent of a transcript: each entry from `first` on as
--- JSON, how many entries there were, the first that could still change, and
--- the conversation's state as JSON.
export type Sent = {
	encoded: { [number]: string },
	first: number,
	count: number,
	live_from: number,
	about: string?,
}

--- A follower that was sent nothing yet, and is sent the entries from
--- `first` on (all of them without it).
function M.fresh(first: number?): Sent
	local from = first or 1
	return { encoded = {}, first = from, count = from - 1, live_from = from }
end

--- The most a piece of a transcript is, in bytes, unless a single entry is
--- more.
M.PIECE = 200000

--- The last entries up to the one at `to`, `last` of them and `M.PIECE`
--- bytes at most, and where they start.
function M.piece(
	conversation: Conversation,
	to: number,
	last: number
): ({ { [string]: any } }, number)
	local from = math.max(to - last + 1, 1)
	local entries = conversation.entries(from, to)
	local size = 0
	for i = #entries, 1, -1 do
		size += #greed.json.encode(entries[i])
		if size > M.PIECE and i < #entries then
			return table.move(entries, i + 1, #entries, 1, {}), from + i
		end
	end
	return entries, from
end

--- What to send a follower that was sent `sent`, which it updates: the
--- entries from the first that changed to the end (`from`, `count`,
--- `entries`) and the conversation's state (`session`); nil when neither
--- changed. Entries before the first that could still change aren't
--- looked at again.
function M.changes(conversation: Conversation, sent: Sent): { [string]: any }?
	local count = conversation.count()
	local before = sent.count
	-- Entries went to before what it has, so what comes now is all new to it.
	sent.first = math.min(sent.first, count + 1)
	local start = math.max(math.min(sent.live_from, before + 1), sent.first)
	local entries = conversation.entries(start, count)
	local from: number? = nil
	local changed: { { [string]: any } } = {}
	local live_from = count
	for i = start, count do
		local entry = entries[i - start + 1]
		local text = greed.json.encode(entry)
		if from == nil and sent.encoded[i] ~= text then
			from = i
		end
		if from then
			table.insert(changed, entry)
		end
		sent.encoded[i] = text
		if i < live_from and live(entry) then
			live_from = i
		end
	end
	for i = count + 1, before do
		sent.encoded[i] = nil
	end
	sent.count = count
	sent.live_from = math.max(live_from, 1)
	if from == nil and count < before then
		-- Entries went, as when a conversation is compacted.
		from = count + 1
	end
	local about = conversation.about()
	local about_text = greed.json.encode(about)
	if from == nil and about_text == sent.about then
		return nil
	end
	sent.about = about_text
	return {
		from = from or count + 1,
		count = count,
		entries = greed.json.array(changed),
		session = about,
	}
end

-- The followers of each conversation, by its id: per connection, what it
-- was sent.
local followers: { [string]: { [number]: Sent } } = {}

--- Tells the followers of the conversation `id` what changed in it.
function M.changed(id: string)
	local following = followers[id]
	if following == nil then
		return
	end
	local ok, conversation = pcall(M.find, id)
	for connection, sent in following do
		local change = if ok then M.changes(conversation, sent) else nil
		if change then
			-- As this plugin: whoever calls this (a provider's listener) may
			-- not answer connections itself.
			local sent_ok, delivered =
				pcall(greed.vouch, greed.control.send, connection, "agent/changed", change)
			if not sent_ok or not delivered then
				following[connection] = nil
			end
		end
	end
end

--- Fails unless `request` came from you, `greed ctl` in your shell.
function M.yours(request: greed.ControlRequest)
	if request.client ~= "shell" then
		error("only greed ctl from your shell may do this")
	end
end

-- How many entries `asked` asks for, within reason.
local function amount(asked: any): number
	return math.clamp(math.floor(tonumber(asked) or 100), 1, 1000)
end

--- `agent/entries`: entries before the one at `before`, for a follower that
--- was sent only the last ones.
function M.entries(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	local conversation = M.find(params.id)
	local to = math.min((tonumber(params.before) or 1) - 1, conversation.count())
	local entries, from = M.piece(conversation, to, amount(params.last))
	return { from = from, entries = greed.json.array(entries) }
end

--- `agent/follow`: the transcript now, or with `last` its last entries; with
--- a connection, it hears `agent/changed` as the transcript changes.
function M.follow(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	local id = params.id
	local conversation = M.find(id)
	local start: number? = nil
	if params.last ~= nil then
		local _, from = M.piece(conversation, conversation.count(), amount(params.last))
		start = from
	end
	local sent = M.fresh(start)
	-- The first time, its state is new, so there's always something.
	local first = assert(M.changes(conversation, sent))
	local connection = request.connection
	if connection then
		followers[id] = followers[id] or {}
		followers[id][connection] = sent
	end
	return first
end

--- Files sent for messages: where they're kept, and the biggest one may be,
--- in bytes, as for one dropped on a window. For tests to change.
M.files = { dir = `{greed.fs.dirs().cache or "."}/agent-files`, most = 50 * 1024 * 1024 }

-- The files sent and not gone with a message yet, by what `agent/file`
-- calls them, and the conversation each is for.
local waiting_files: { [string]: File & { id: string } } = {}

--- `agent/file`: a piece of a file for a message to the agent. It's kept
--- under its own name, in a folder of its own.
function M.file(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	if not M.find(params.id).about().files then
		error("this agent takes no files from here", 0)
	end
	local bytes: string = assert(
		greed.base64.decode(tostring(params.data)),
		"agent/file takes a piece of a file as base64"
	)
	local begun: any = params.file
	local key: string = begun or greed.hash.random(8)
	local file = waiting_files[key]
	if begun and (file == nil or file.id ~= params.id or file.size ~= params.from) then
		error("a piece of the file went missing: send it again", 0)
	end
	local size = (if file then file.size else 0) + #bytes
	if size > M.files.most then
		error(`a file may be {M.files.most // (1024 * 1024)} MB at most`, 0)
	end
	if file == nil then
		-- Only its name, whatever path or control characters came with it.
		local plain = string.gsub(tostring(params.name), "%c", "")
		local name = string.match(plain, "[^/\\]+$") or "file"
		if name == "." or name == ".." then
			name = "file"
		end
		file = { id = params.id, path = `{M.files.dir}/{key}/{name}`, name = name, size = 0 }
		waiting_files[key] = file
	end
	local ok, why = greed.fs.write(file.path, bytes, { private = true, append = file.size > 0 })
	if not ok then
		error(why or "it can't be kept", 0)
	end
	file.size = size
	return { file = key, size = size }
end

--- `agent/send`: a message to the agent, as you'd type it, maybe with images
--- and files.
function M.send(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	if type(params.text) ~= "string" then
		error("agent/send needs text")
	end
	local conversation = M.find(params.id)
	local images: { string }? = nil
	if type(params.images) == "table" and #params.images > 0 then
		if not conversation.about().images then
			error("this agent takes no images from here")
		end
		local read: { string } = {}
		for _, data in params.images do
			local bytes = if type(data) == "string" then greed.base64.decode(data) else nil
			if bytes == nil then
				error("agent/send takes images as base64")
			end
			table.insert(read, bytes)
		end
		images = read
	end
	local files: { File } = {}
	local keys: { any } = if type(params.files) == "table" then params.files else {}
	for _, key in keys do
		local file = waiting_files[tostring(key)]
		if file == nil or file.id ~= params.id then
			error("a file for the message isn't here any more: attach it again", 0)
		end
		table.insert(files, { path = file.path, name = file.name, size = file.size })
	end
	local problem = conversation.send(params.text, images, files)
	if problem then
		error(problem)
	end
	for _, key in keys do
		waiting_files[tostring(key)] = nil
	end
	return { sent = true }
end

--- The biggest an image goes as it is, in bytes; over it, it goes as a JPEG,
--- which is much smaller for a photo.
M.IMAGE_AS_IS = 300000

--- `agent/image`: an image of the transcript, by the id its entry has.
function M.image(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	local image = M.find(params.id).image
	if image == nil then
		error("it has no images")
	end
	local bytes, why = image(tostring(params.image))
	if bytes == nil then
		error(why or "it can't be read", 0)
	end
	if #bytes > M.IMAGE_AS_IS then
		-- As big as it was: images are scaled down when they're taken in.
		local jpeg = greed.image.jpeg(bytes, 10000)
		if jpeg and #jpeg < #bytes then
			return { data = greed.base64.encode(jpeg), type = "image/jpeg" }
		end
	end
	return { data = greed.base64.encode(bytes), type = "image/png" }
end

--- `agent/answer`: answers the question the agent waits on with one of its
--- options, a rejection maybe with what to do instead.
function M.answer(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	local conversation = M.find(params.id)
	-- Never the question that happens to be open: you may have seen another.
	if type(params.question) ~= "string" or type(params.option) ~= "string" then
		error(
			"an answer names its question; reload the page, or update Greed where it came from",
			0
		)
	end
	local why = conversation.answer({
		question = params.question,
		option = params.option,
		note = if type(params.note) == "string" then params.note else nil,
		confirmed = params.confirmed == true,
	})
	if why then
		error(why, 0)
	end
	return { answered = true }
end

--- `agent/stop`: stops what the agent does now; it stays.
function M.stop(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local stop = M.find((request.params or {}).id).stop
	if stop == nil then
		error("it can't be stopped from here")
	end
	stop()
	return { stopped = true }
end

--- `agent/unqueue`: takes back the messages of yours it hasn't got yet, to
--- change or delete; `text` is nil when none were yours.
function M.unqueue(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local unqueue = M.find((request.params or {}).id).unqueue
	if unqueue == nil then
		error("it doesn't queue messages", 0)
	end
	return { text = unqueue() }
end

-- The choices picked on the way that `path` lists.
local function steps(path: any): { string }
	local out: { string } = {}
	for _, value in if type(path) == "table" then path else {} do
		table.insert(out, tostring(value))
	end
	return out
end

--- `agent/choices`: what one of its slash commands takes, to pick from.
function M.choices(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	local choices = M.find(params.id).choices
	local step = choices and choices(tostring(params.name), steps(params.path))
	if step == nil then
		error("there's nothing to pick from", 0)
	end
	local out = table.clone(step)
	out.choices = greed.json.array(out.choices)
	return out
end

--- `agent/choose`: picks one of what `agent/choices` lists.
function M.choose(request: greed.ControlRequest): { [string]: any }
	M.yours(request)
	local params = request.params or {}
	local choose = M.find(params.id).choose
	if choose == nil then
		error("there's nothing to pick from", 0)
	end
	local problem, id = choose(tostring(params.name), steps(params.path))
	if problem then
		error(problem, 0)
	end
	return { chosen = true, id = id }
end

registry.method("agent/follow", M.follow)
registry.method("agent/entries", M.entries)
registry.method("agent/file", M.file)
registry.method("agent/send", M.send)
registry.method("agent/image", M.image)
registry.method("agent/answer", M.answer)
registry.method("agent/stop", M.stop)
registry.method("agent/unqueue", M.unqueue)
registry.method("agent/choices", M.choices)
registry.method("agent/choose", M.choose)

greed.on("control.closed", function(event: greed.ControlClosed)
	for _, following in followers do
		following[event.connection] = nil
	end
end)

return M
