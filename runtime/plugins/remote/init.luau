-- Your agents from anywhere, through Matrix: a session followed in a room
-- of its own, which a Matrix account of Greed's own (a bot) makes and asks
-- you to, in a space for the machine, so any Matrix app lists every
-- session followed on every machine. What you write there goes to the
-- agent, as from its box; it answers there, a line saying how its turn
-- goes as it works, its tool calls in a thread under your message, and its
-- questions answered with a reaction. Writing in the project's room starts
-- a new session of Greed's own agent here.
--
--     greed.option.set("remote-matrix-account", "@greed:example.org")
--     greed.option.set("remote-matrix-user", "@you:example.org")
--
-- The account signs in with `:chat` like any other; only what
-- `remote-matrix-user` writes or reacts is listened to.

local greed = require("@greed")
local core = require("@core")
local chat = require("@chat")
local acp = require("@acp")
local agent = require("@agent")
local render = require("@self/render")

local backend = chat.backend

type Session = acp.Session

greed.option.define({
	name = "remote-matrix-account",
	doc = 'The Matrix account Greed talks to you through, signed in with :chat, like "@greed:example.org"',
	default = "",
})

greed.option.define({
	name = "remote-matrix-user",
	doc = 'You on Matrix, the only one it listens to, like "@you:example.org"',
	default = "",
})
for _, name in { "remote-matrix-account", "remote-matrix-user" } do
	core.risk.option(name, "changes who your agents listen to")
end

local M = {}

M.render = render

--- How long it waits between changes to a room, in milliseconds: a model
--- writes faster than a room is worth changing.
M.EVERY = 1500

-- What's posted of an entry (or a status line): its event and text.
type Posted = { event: string, text: string }

-- A session followed in a room.
type Link = {
	session: Session,
	room: string,
	-- What came before it was followed, left out.
	skip: { [any]: boolean },
	posted: { [any]: Posted },
	-- What you wrote in the room, waiting to show up as the session's
	-- entries, oldest first, and the user entries that did.
	sent: { { text: string, event: string } },
	from_room: { [any]: string },
	-- The questions posted, by event, to answer with a reaction.
	asks: { [string]: any },
	-- The title the room's name and the account's name in it were last
	-- set from.
	titled: string?,
	dirty: boolean,
	flushing: boolean,
	-- Whether it keeps telling the room the agent works (`keep_alive`).
	alive: boolean?,
	-- Whether it's kept (`keep`) as followed.
	kept: boolean?,
}

local links: { [number]: Link } = {}
local by_room: { [string]: Link } = {}

-- What's kept for a project: its room, and by the id its agent keeps a
-- session by, each session's room and whether it's followed, to follow it
-- again once it's taken up again.
type Kept = {
	project: string?,
	sessions: { [string]: string },
	followed: { [string]: boolean },
}

-- The file `name` in Greed's data folder, nil without one.
local function data_file(name: string): string?
	local data = greed.fs.dirs().data
	return if data then `{data}/remote/{name}` else nil
end

-- What `file` holds, decoded; nil when it's missing or not a table.
local function read_json(file: string?): any
	local text: string? = if file then greed.fs.read(file) else nil
	local ok, decoded = pcall(greed.json.decode, text or "{}")
	return if ok and type(decoded) == "table" then decoded else nil
end

local function write_json(file: string?, value: any)
	if file then
		greed.fs.mkdir((string.gsub(file, "/[^/]*$", "")))
		greed.fs.write(file, greed.json.encode(value), { private = true })
	end
end

local function kept_file(root: string): string?
	return data_file(`{string.sub(greed.hash.sha256(root), 1, 16)}.json`)
end

local function load(root: string): Kept
	local decoded = read_json(kept_file(root))
	if decoded then
		return {
			project = decoded.project,
			sessions = decoded.sessions or {},
			followed = decoded.followed or {},
		}
	end
	return { sessions = {}, followed = {} }
end

local function save(root: string, kept: Kept)
	write_json(kept_file(root), kept)
end

-- An option's value trimmed, nil when it's empty.
local function option(name: string): string?
	local value = core.text.trim(tostring(greed.option.get(name) or ""))
	return if value == "" then nil else value
end

--- The account Greed writes from, by its key in chat ("matrix @greed:x"),
--- or nil and why when it isn't set up.
function M.account(): (string?, string?)
	local id = option("remote-matrix-account")
	if id == nil then
		return nil,
			'set remote-matrix-account to the Matrix account Greed talks to you through, signed in with :chat-login: greed.option.set("remote-matrix-account", "@greed:example.org") in your init.luau'
	end
	return id, nil
end

local function user(): string?
	return option("remote-matrix-user")
end

-- Whether `sender` is you: never when you aren't set.
local function from_you(sender: string?): boolean
	local you = user()
	return you ~= nil and sender == you
end

local function ask(method: string, params: { [string]: any }): (any, string?)
	local account, why = M.account()
	if account == nil then
		return nil, why
	end
	params.account = account
	return backend.ask("matrix", method, params)
end

-- This machine's space, where its rooms go, kept for every project: made
-- the first time, and again for another account. Nil and why when it
-- can't be made.
local function space(you: string): (string?, string?)
	local file = data_file("space.json")
	local kept = read_json(file)
	local account = M.account()
	if kept and kept.space and kept.account == account then
		return kept.space, nil
	end
	local host = agent.host().name
	local made, why = ask("create", {
		name = `Greed · {host}`,
		topic = `The agents followed on {host}`,
		invite = { you },
		space = true,
	})
	if made == nil then
		return nil, why
	end
	write_json(file, { space = made.room, account = account })
	return made.room, nil
end

-- Makes the room `name` in this machine's space and asks you to it: its
-- id, or nil and why.
local function make_room(name: string, topic: string): (string?, string?)
	local you = user()
	if you == nil then
		return nil,
			'set remote-matrix-user to your own Matrix id, the one you write from: greed.option.set("remote-matrix-user", "@you:example.org") in your init.luau'
	end
	local parent, problem = space(you)
	if parent == nil then
		return nil, problem
	end
	local made, why =
		ask("create", { name = name, topic = topic, invite = { you }, parent = parent })
	if made == nil then
		return nil, why
	end
	return made.room, nil
end

local function post(
	room: string,
	text: string,
	notice: boolean,
	fields: { [string]: any }?
): string?
	local params: { [string]: any } = fields or {}
	params.room, params.text, params.notice = room, text, notice
	local sent = ask("post", params)
	return if sent then sent.event else nil
end

-- What tells `s` apart in a room: its title, or while it was asked
-- nothing, its label ("Greed 2").
local function title_of(s: Session): string
	local title = acp.title(s)
	return if title == acp.UNTITLED then s.name else core.text.clip(title, 60)
end

-- What the name of a room of `s` starts with: its project.
local function project_prefix(s: Session): string
	return `{core.project.basename(s.root)} · `
end

-- What the room of `s` is called: the project, then the session.
local function room_name(s: Session): string
	return project_prefix(s) .. title_of(s)
end

-- Brings link `l`'s room up to date with its session.
local function sync(l: Link): boolean
	local s = l.session
	-- Named after the session, and the account named so in it, so what it
	-- says there reads as from the session.
	local title = title_of(s)
	if title ~= l.titled then
		l.titled = title
		ask("rename", { room = l.room, name = room_name(s) })
		ask("nick", { room = l.room, name = title })
	end
	local wanted = render.posts(s, l.skip, function(entry: any): boolean
		if l.from_room[entry] then
			return true
		end
		local first = l.sent[1]
		if first == nil or entry.kind ~= "user" then
			return false
		end
		local typed = entry.text or ""
		if entry.images then
			typed = acp.without_chips(typed)
		end
		typed = core.text.trim(typed)
		-- Messages queued while it worked go to it as one.
		local texts: { string } = {}
		for i, one in l.sent do
			texts[i] = one.text
			if core.text.trim(table.concat(texts, "\n\n")) == typed then
				for _ = 1, i do
					table.remove(l.sent, 1)
				end
				l.from_room[entry] = first.event
				return true
			end
		end
		return false
	end)
	for _, one in wanted do
		local was = l.posted[one.key]
		if was and was.text == one.text then
			continue
		end
		local thread: string? = nil
		if one.turn ~= nil then
			local root = l.posted[one.turn]
			thread = if root then root.event else l.from_room[one.turn]
		end
		if was then
			post(l.room, one.text, one.notice, { replace = was.event })
			was.text = one.text
		else
			local event = post(l.room, one.text, one.notice, { thread = thread })
			if event then
				l.posted[one.key] = { event = event, text = one.text }
				if one.key.kind == "permission" then
					l.asks[event] = one.key
				end
				-- Images you sent it in Greed follow your message.
				local images = one.key.images
				if images then
					for _, image in images do
						local _, why = backend.upload("matrix", {
							account = M.account(),
							room = l.room,
						}, image.path)
						if why then
							greed.debug.log(`remote: an image didn't go: {why}`)
						end
					end
				end
			end
		end
	end
	return true
end

-- Syncs `l` now unless it is already, then again every `EVERY` while it
-- keeps changing.
local function flush(l: Link)
	l.dirty = true
	if l.flushing then
		return
	end
	l.flushing = true
	greed.spawn(function()
		while l.dirty and links[l.session.id] == l do
			l.dirty = false
			local ok, err = pcall(sync, l)
			if not ok then
				greed.debug.log(`remote: {err}`)
			end
			greed.sleep(M.EVERY)
		end
		l.flushing = false
	end)
end

--- How often, in milliseconds, the room hears the account is still
--- writing while the agent works: Matrix's notice of it lasts 4s.
M.TYPING = 3000

-- While `l`'s session works: the room shows the account writing, and the
-- status line is looked at again, so its time goes up.
local function keep_alive(l: Link)
	if l.alive then
		return
	end
	l.alive = true
	greed.spawn(function()
		while links[l.session.id] == l and l.session.status == "working" do
			ask("typing", { room = l.room, on = true })
			greed.sleep(M.TYPING)
			flush(l)
		end
		ask("typing", { room = l.room, on = false })
		l.alive = false
	end)
end

local function intro(s: Session): string
	return `Following **{s.name}** in \`{s.root}\`. Write here to talk to it; `
		.. "answer its questions with 👍 (yes), 🚀 (always) or 👎 (no, or reply with what to do instead); "
		.. "`stop` or 🛑 stops what it's doing."
end

-- Keeps that `l`'s session is followed, and its room, once its agent has
-- given it an id.
local function keep(l: Link)
	local s = l.session
	local id = s.session_id
	if id and not l.kept then
		l.kept = true
		local kept = load(s.root)
		kept.sessions[id] = l.room
		-- Claude Code in a terminal has its workspace's name for an id, which
		-- another one gets once it's gone.
		if s.agent ~= "claude-terminal" then
			kept.followed[id] = true
		end
		save(s.root, kept)
	end
end

-- Keeps that `s` isn't followed any more, once it has an id.
local function forget(s: Session)
	local id = s.session_id
	local kept = load(s.root)
	if id and kept.followed[id] then
		kept.followed[id] = nil
		save(s.root, kept)
	end
end

-- The sessions that aren't followed again: false for one looked at
-- already, true for one you stopped following.
local settled: { [number]: boolean } = {}

--- Follows session `s` in a room of its own, made the first time, from
--- now on, also once it's taken up again, until `M.unfollow`. Its room, or
--- nil and why. `again` when Greed does it, for a session followed before.
function M.follow(s: Session, again: boolean?): (string?, string?)
	-- Its id, and so its room, are known once its agent has told its
	-- conversation, which stays out of the room.
	while s.loading do
		greed.sleep(50)
	end
	local existing = links[s.id]
	if existing then
		return existing.room, nil
	end
	local room = if s.session_id then load(s.root).sessions[s.session_id] else nil
	if room == nil then
		local made, why = make_room(room_name(s), `Greed: {s.name} in {s.root}`)
		if made == nil then
			return nil, why
		end
		room = made
	end
	local into: string = room :: string
	-- What's there already stays out, but a question still waiting.
	local skip: { [any]: boolean } = {}
	for _, entry in s.entries do
		if not (entry.kind == "permission" and entry.chosen == nil) then
			skip[entry] = true
		end
	end
	local l: Link = {
		session = s,
		room = into,
		skip = skip,
		posted = {},
		sent = {},
		from_room = {},
		asks = {},
		dirty = false,
		flushing = false,
	}
	-- The room's session from before it was taken up again.
	local before = by_room[into]
	if before then
		links[before.session.id] = nil
	end
	links[s.id] = l
	by_room[into] = l
	settled[s.id] = false
	keep(l)
	post(
		into,
		if again then `**{s.name}** is taken up again; write here as before.` else intro(s),
		true
	)
	flush(l)
	return into, nil
end

--- Stops following session `s`, also when it's taken up again; its room
--- stays.
function M.unfollow(s: Session)
	settled[s.id] = true
	forget(s)
	local l = links[s.id]
	if l then
		links[s.id] = nil
		by_room[l.room] = nil
		post(l.room, "Not followed here any more.", true)
	end
end

--- Whether session `s` is followed, and in which room.
function M.followed(s: Session): string?
	local l = links[s.id]
	return if l then l.room else nil
end

--- This project's room, where writing starts a new session of Greed's own
--- agent; made the first time. Its id, or nil and why.
function M.project_room(): (string?, string?)
	local root = core.project.root()
	local known = load(root).project
	if known then
		return known, nil
	end
	local room, why = make_room(
		`{core.project.basename(root)} · Greed`,
		`Write here to start an agent in {root}`
	)
	if room == nil then
		return nil, why
	end
	-- Read now: making the room took a while.
	local kept = load(root)
	kept.project = room
	save(root, kept)
	return room, nil
end

-- Starts a session of Greed's own agent on `text`, written in the
-- project's `room`, and follows it.
local function start_from(room: string, text: string)
	local greed_agent = acp.installed("greed")
	if greed_agent == nil then
		post(room, "Greed's agent isn't set up here.", true)
		return
	end
	local s, why = acp.start(greed_agent, core.project.root())
	if s == nil then
		post(room, `Can't start Greed's agent: {why}`, true)
		return
	end
	local into, err = M.follow(s)
	if into == nil then
		post(room, `Can't make its room: {err}`, true)
		return
	end
	post(room, `Started **{s.name}**: its room is on its way to you.`, true)
	local l = links[s.id]
	-- Its first message is in the project's room; the session's room
	-- shows it again, as from Greed.
	local problem = acp.send(s, text)
	if problem then
		post(into, `Can't send that: {problem}`, true)
	end
	flush(l)
end

-- What you wrote in a followed room or the project's.
local function heard(said: any)
	local l = by_room[said.room]
	local text: string = core.text.trim(said.text or "")
	local media = said.media
	local image = media ~= nil and (said.kind == "image" or said.kind == "sticker")
	-- An image's text is its file's name unless you wrote a caption.
	if image and text == media.name then
		text = ""
	end
	if (text == "" and not image) or said.changed then
		return
	end
	if l == nil then
		if said.room == load(core.project.root()).project and text ~= "" then
			greed.spawn(start_from, said.room, text)
		end
		return
	end
	local s = l.session
	if string.lower(text) == "stop" then
		acp.cancel(s, "by you, from Matrix")
		post(l.room, "Stopped.", true)
		return
	end
	if image then
		local bytes, why = backend.media("matrix", {
			account = M.account(),
			room = said.room,
			event = said.event,
		})
		local ok, trouble = false, why
		if bytes then
			ok, trouble = acp.attach(s, bytes)
		end
		if not ok then
			post(l.room, `Can't pass that image on: {trouble or "it didn't come"}`, true)
			return
		end
	end
	local function send()
		table.insert(l.sent, { text = text :: string, event = said.event })
		local problem = acp.send(s, text)
		if problem then
			table.remove(l.sent)
			post(l.room, `Can't send that: {problem}`, true)
		end
		flush(l)
	end
	-- One of the session's chat commands, like /model opus. Matrix apps
	-- take a leading / for their own commands, so ! does the same
	-- (!model opus), and !help says what there is. Any other word goes to
	-- the agent as written.
	local word = if image then nil else string.match(text, "^[!/](%a.*)$")
	if word == nil then
		send()
	elseif string.lower(word) == "help" then
		post(l.room, `You can write:\n{acp.slash_help(s)}\n\n(with ! or /)`, true)
	else
		greed.spawn(function()
			local ran, reply = acp.slash(s, "/" .. word)
			if ran then
				post(l.room, reply or "", true)
			else
				send()
			end
		end)
	end
end

-- The option kind each reaction picks: those questions show, and a few more.
local KINDS: { [string]: string } = { ["✅"] = "allow_once", ["❌"] = "reject_once" }
for kind, reaction in render.REACTIONS :: { [string]: string } do
	KINDS[reaction] = kind
end

-- The option of `permission` reaction `key` (without its variation
-- selector) picks, if any.
local function option_for(permission: any, key: string): string?
	local kind = KINDS[key]
	if kind == nil then
		return nil
	end
	-- Without that one, another of its sort: "allow" or "reject".
	local sort = string.match(kind, "^(%a+)_") or kind
	local fallback: string? = nil
	for _, option in permission.options do
		if option.kind == kind then
			return option.id
		elseif fallback == nil and string.sub(option.kind or "", 1, #sort) == sort then
			fallback = option.id
		end
	end
	return fallback
end

local function reacted(r: any)
	local l = by_room[r.room]
	if l == nil then
		return
	end
	local key = string.gsub(r.key, "\u{FE0F}", "")
	if key == "🛑" then
		acp.cancel(l.session, "by you, from Matrix")
		return
	end
	local entry = l.asks[r.event]
	if entry == nil or entry.chosen ~= nil then
		return
	end
	local option = option_for(entry.permission, key)
	if option then
		acp.choose(l.session, option, nil, entry.permission.id)
		flush(l)
	end
end

-- Whether `key`, an account in chat, is Greed's account.
local function ours(key: string): boolean
	local account = M.account()
	return account ~= nil and key == `matrix {account}`
end

-- What came from the room, handled one at a time by a task of this
-- plugin's own: chat tells of it in code that runs with less than an agent
-- needs (the service's), and the agent's turn runs with what this plugin
-- may do.
local inbox: { () -> boolean } = {}
local waking: greed.Signal? = nil

local function deliver(handle: () -> boolean)
	table.insert(inbox, handle)
	local wake = waking
	if wake then
		waking = nil
		wake:send(true)
	end
end

greed.spawn(function()
	while true do
		local handle = table.remove(inbox, 1)
		if handle then
			local ok, err = pcall(handle)
			if not ok then
				greed.debug.log(`remote: {err}`)
			end
		else
			local wake = greed.signal()
			waking = wake
			wake:wait()
		end
	end
end)

backend.on_said(function(key: string, messages: { any })
	if not ours(key) then
		return
	end
	for _, said in messages do
		if not said.mine and said.sender and from_you(said.sender.id) then
			deliver(function()
				heard(said)
				return true
			end)
		end
	end
end)

backend.on_reacted(function(key: string, r: any)
	if ours(key) and not r.mine and from_you(r.sender) then
		deliver(function()
			reacted(r)
			return true
		end)
	end
end)

-- You named a followed room: the session is called that too, without the
-- project in front. The room keeps the name you gave it.
local function renamed(r: any)
	local l = by_room[r.room]
	if l == nil then
		return
	end
	local s = l.session
	local project = project_prefix(s)
	local name = r.name
	if string.sub(name, 1, #project) == project then
		name = string.sub(name, #project + 1)
	end
	-- Matrix tells of a name both as the room's state and in its timeline.
	if name == s.named then
		return
	end
	acp.rename(s, name)
	l.titled = title_of(s)
	ask("nick", { room = l.room, name = l.titled })
end

backend.on_renamed(function(key: string, r: any)
	if ours(key) and not r.mine and from_you(r.sender) then
		deliver(function()
			renamed(r)
			return true
		end)
	end
end)

-- Follows `s` again if it's one taken up again that was followed when it
-- stopped, once its agent has told its conversation.
local function follow_again(s: Session)
	local id, stopped = s.session_id, settled[s.id]
	if stopped == false or id == nil or s.loading or s.status == "starting" then
		return
	end
	settled[s.id] = false
	if stopped then
		-- While it was still loading.
		forget(s)
		return
	end
	if s.status == "exited" or not (M.account() and user()) or not load(s.root).followed[id] then
		return
	end
	greed.spawn(function()
		M.follow(s, true)
		if M.followed(s) then
			acp.note(s, "followed in Matrix again, as before; :remote-stop ends it")
		end
	end)
end

acp.on_changed(function(s: Session)
	local l = links[s.id]
	if l == nil then
		follow_again(s)
	else
		keep(l)
		flush(l)
		if s.status == "working" then
			keep_alive(l)
		end
	end
end)

-- Asks chat's owner to pass Greed's account's messages here, once it's
-- set; again when the option changes.
local function hear()
	local account = M.account()
	if account then
		greed.spawn(function()
			backend.start()
			backend.hear(`matrix {account}`)
		end)
	end
end
hear()
greed.on("option.changed", function(event: any)
	if event.name == "remote-matrix-account" then
		hear()
	end
end)

greed.command({
	name = "remote",
	doc = "Follow the agent session shown here in a Matrix room, to talk to it from your phone or any Matrix app",
	run = function(ctx)
		local s = acp.of(ctx.buffer)
		if s == nil then
			greed.echo("open an agent's transcript first")
			return
		end
		greed.spawn(function()
			local room, why = M.follow(s)
			if room then
				greed.echo(`{s.name} is followed in Matrix now`)
			else
				-- In the transcript, where you typed /remote: an echo goes by unseen.
				acp.note(s, `not followed in Matrix: {why or "it didn't work"}`)
			end
		end)
	end,
})

acp.slash_command({
	name = "remote",
	doc = "Follow this session in a Matrix room, to talk to it from your phone or any Matrix app",
	command = "remote",
})

greed.command({
	name = "remote-stop",
	doc = "Stop following the agent session shown here in Matrix",
	run = function(ctx)
		local s = acp.of(ctx.buffer)
		if s then
			greed.spawn(M.unfollow, s)
		end
	end,
})

greed.command({
	name = "remote-project",
	doc = "Make this project's Matrix room, where writing starts a new agent here",
	run = function()
		greed.spawn(function()
			local room, why = M.project_room()
			greed.echo(if room then "the project's room is made: accept the invite" else why or "")
		end)
	end,
})

return M
