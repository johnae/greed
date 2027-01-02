-- Mail as objects, `mail:KEY` for a message or a whole thread: to inspect,
-- to find from `space space` or a note, and to act on from any session,
-- by you or an agent (core.objects). In a list or a thread the actions do
-- what their keys do; anywhere else they're done by key.

local greed = require("@greed")
local core = require("@core")
local backend = require("./backend")

local OUTSIDE = "mail the user received"

--- What these need of the mail plugin (init.luau).
export type Mail = {
	who: (from: string) -> string,
	text_of: (message: backend.Message) -> string,
	tagged: (tags: { string }, tag: string) -> string?,
	todo_text: (message: backend.Summary) -> string,
	add_todo: (message: backend.Summary, text: string) -> (),
	read: (key: string, found: { string }?, at: string?) -> (),
	open_link: (named: string) -> (),
	write: (draft: backend.Draft, kept: string?) -> (),
	send_reply: (key: string, all: boolean, text: string) -> string?,
	show_page: (key: string) -> (),
	--- What a change to `target` is made on, where its list or thread
	--- shows: the messages, and whether any is unread and flagged.
	chosen: (target: core.Target) -> Chosen?,
	--- Makes a change on what's chosen in `buffer`, or by key without one.
	act: (chosen: Chosen, action: string, tag: string?, buffer: greed.Buffer?) -> (),
}
export type Chosen = { keys: { string }, unread: boolean, flagged: boolean, tags: { string } }

local function object(m: backend.Summary, mail: Mail): core.Object
	return {
		kind = "mail",
		id = `mail:{m.key}`,
		label = `{mail.who(m.from)}: {m.subject}`,
		value = m.key,
	}
end

return function(mail: Mail)
	-- The thread with `key`, or the one of the message `key` is, and the
	-- message itself: a thread's is its last.
	local function found(key: string): (backend.Thread?, backend.Message?)
		local thread = backend.get().thread(key)
		if thread == nil or #thread.messages == 0 then
			return nil, nil
		end
		for _, m in thread.messages do
			if m.key == key then
				return thread, m
			end
		end
		return thread, thread.messages[#thread.messages]
	end

	local function message(key: string): backend.Message
		local _, m = found(key)
		return m or error("that mail is gone", 0)
	end

	core.objects.kind({
		name = "mail",
		doc = "Your mail, by the key its search gives: a message, or a thread",
		outside = OUTSIDE,
		personal = true,
		get = function(key: string): core.Object?
			-- Without mail set up there's none, and no service to start.
			local m: backend.Message? = nil
			if backend.configured() then
				m = select(2, found(key))
			end
			if m == nil then
				return nil
			end
			local out = object(m, mail)
			out.id, out.value = `mail:{key}`, key
			return out
		end,
		open = mail.open_link,
		inspect = function(key: string): { [string]: any }
			local thread = found(key)
			local m = message(key)
			local attached = {}
			for _, one in m.attachments do
				table.insert(attached, one.name)
			end
			return {
				subject = m.subject,
				from = m.from,
				to = m.to,
				cc = if m.cc ~= "" then m.cc else nil,
				date = m.date,
				unread = m.unread,
				flagged = m.flagged,
				tags = m.tags,
				text = mail.text_of(m),
				attached = if #attached > 0 then attached else nil,
				messages = if thread then #thread.messages else nil,
			}
		end,
		relations = function(key: string): { [string]: { core.Object } }
			local thread, this = found(key)
			local others: { core.Object } = {}
			if thread and this then
				for _, m in thread.messages do
					if m.key ~= this.key then
						table.insert(others, object(m, mail))
					end
				end
			end
			return { thread = others }
		end,
		refs = function(key: string): { string }
			local m = message(key)
			return greed.index.refs(`{m.subject}\n{m.text or ""}`)
		end,
	})

	-- The actions, `run` getting what's chosen: the message or thread, or in
	-- a list what its row stands for.
	local function action(
		name: string,
		doc: string,
		run: (chosen: Chosen, target: core.Target, given: core.Given) -> (),
		asks: { core.Field }?
	)
		core.actions.action({
			kind = "mail",
			name = name,
			doc = doc,
			asks = asks,
			run = function(target: core.Target, given: core.Given)
				local chosen = if target.buffer then mail.chosen(target) else nil
				if chosen == nil then
					local m = message(target.value)
					chosen = {
						keys = { target.value },
						unread = m.unread,
						flagged = m.flagged,
						tags = m.tags,
					}
				end
				run(chosen :: Chosen, target, given)
			end,
		})
	end

	core.actions.action({
		kind = "mail",
		name = "read",
		doc = "Read the thread",
		offers = function(target: core.Target): boolean
			local buffer = target.buffer
			return buffer == nil or buffer:kind() ~= "mail-thread"
		end,
		run = function(target: core.Target)
			if target.buffer then
				greed.run("mail-read")
			else
				mail.read(target.value, nil, target.value)
			end
		end,
	})
	core.actions.set_default("mail", "read")

	for _, all in { false, true } do
		core.actions.action({
			kind = "mail",
			name = if all then "reply-all" else "reply",
			doc = if all then "Reply to everyone it went to" else "Reply to who sent it",
			asks = {
				{
					name = "text",
					doc = "The reply, which is then sent as you, above the quoted mail; without it, the "
						.. "user writes one",
					optional = true,
				},
			},
			sends = function(_target: core.Target, given: core.Given): boolean
				return given.text ~= nil
			end,
			shows = function(target: core.Target): string?
				local draft, err = backend.get().draft(message(target.value).key, all)
				if draft == nil then
					return `Can't tell who it goes to: {err or "that mail is gone"}`
				end
				local cc = if draft.cc ~= "" then `\nCc: {draft.cc}` else ""
				return `To: {draft.to}{cc}\nSubject: {draft.subject}`
			end,
			run = function(target: core.Target, given: core.Given)
				local key = message(target.value).key
				if given.text then
					local why = mail.send_reply(key, all, given.text)
					if why then
						error(why, 0)
					end
					return
				end
				local draft, err = backend.get().draft(key, all)
				if draft then
					mail.write(draft)
				else
					greed.echo(err or "that mail is gone")
				end
			end,
		})
	end

	action("archive", "Move it to the archive", function(chosen, target)
		mail.act(chosen, "archive", nil, target.buffer)
	end)
	action("trash", "Move it to the trash", function(chosen, target)
		mail.act(chosen, "trash", nil, target.buffer)
	end)
	action("toggle-read", "Mark it read, or unread", function(chosen, target)
		mail.act(chosen, if chosen.unread then "read" else "unread", nil, target.buffer)
	end)
	action("toggle-flag", "Flag it, or take the flag off", function(chosen, target)
		mail.act(chosen, if chosen.flagged then "unflag" else "flag", nil, target.buffer)
	end)
	action("tag", "Put a tag on it, or take one off", function(chosen, target, given)
		local have = mail.tagged(chosen.tags, given.tag)
		mail.act(chosen, if have then "untag" else "tag", have or given.tag, target.buffer)
	end, { { name = "tag", doc = "Tag" } })
	action("todo", "Make a todo of it", function(_, target, given)
		if string.match(given.text, "%S") then
			mail.add_todo(message(target.value), given.text)
		end
	end, {
		{
			name = "text",
			doc = "Todo for your inbox",
			start = function(target: core.Target): string?
				-- Ending in a space, for when it's due to be typed after it.
				return mail.todo_text(message(target.value)) .. " "
			end,
		},
	})
	core.actions.action({
		kind = "mail",
		name = "browser",
		doc = "Open it in a web browser",
		run = function(target: core.Target)
			if target.buffer then
				greed.run("mail-browser")
			else
				mail.show_page(message(target.value).key)
			end
		end,
	})
end
