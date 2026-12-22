-- UI blocks: small live interfaces, each a Luau script that returns the
-- elements to show, drawn with core.ui. An agent writes one into its answer
-- or opens one with `ui_show`; you can open one from a file, keep it
-- (`:ui-save`) as a command and a key, and see one live in a Markdown
-- document's ```ui fence.
--
-- A block isn't a plugin: its script sees nothing of Greed (script.luau),
-- so it needs no review. What it can do is name commands, and one that
-- does more than look asks you first, once for each and where the block
-- came from, through the same approvals as Markdown's runnable blocks.

local greed = require("@greed")
local core = require("@core")
local compile = require("@self/compile")
local script = require("@self/script")
local blocks = require("@blocks")

local ui = core.ui

local M = {}

export type Instance = compile.Instance

M.compile = compile

local KIND = "ui"

-- Where saved blocks go: the config folder's `ui/`.
local function saved_dir(): string?
	local config = greed.fs.dirs().config
	return config and `{config}/ui`
end

M.saved_dir = saved_dir

--- How `open` shows a block: its float's `title`, `where` ("float", or
--- "pane" beside the focused one) and where its permissions are kept
--- (`origin`).
export type OpenOptions = {
	title: string?,
	where: string?,
	origin: string?,
	inst: Instance?,
}

--- A saved block's title, leader key and where it opens, where it was
--- shown before (`from`, like "agent"), whose Allows of its commands it
--- keeps, and what else you let it run (`allow`, texts from `asks`).
export type SaveOptions = {
	title: string?,
	key: string?,
	where: string?,
	from: string?,
	allow: { string }?,
}

--- A block shown in a buffer: `inst` is its state, `view` its drawing.
export type Shown = {
	inst: Instance,
	view: core.UiView,
	-- Whether the block is its own, rather than a document's it shares.
	own: boolean,
	-- Sets new text, as an answer streams in or a file's saved, keeping
	-- the state.
	update: (source: string) -> (),
}

-- What each buffer showing a block shows, by its id.
local showing: { [number]: Shown } = {}

-- Closes `view`, a block's float or pane; the project's last pane, which
-- stays, shows another file instead, as closing a file does.
local function close_view(view: greed.View)
	if not view:close() and view:valid() then
		core.file.close(view:buffer())
	end
end

local function key_of(value: any): string
	return if type(value) == "string" then value else tostring(value)
end

-- A bar across the row of a plain table the cursor of `view` is on, as a
-- terminal tool marks the row it acts on.
local function show_bar(view: greed.View, drawn: core.UiView, inst: Instance)
	local buffer = view:buffer()
	local line = buffer:line_of(view:cursor())
	local marks: { greed.Mark } = {}
	if compile.name_of(inst, drawn:value_on(line)) then
		table.insert(marks, {
			from = buffer:line_start(line),
			to = buffer:line_end(line),
			line = true,
			style = "shell.selected",
		})
	end
	view:decorate("ui-block.bar", marks)
end

-- Lets a block go: nothing it read or ran goes on.
local function forget(inst: Instance)
	inst.gone = true
	compile.stop(inst)
end

-- Puts the cursors of `buffer`'s views where `inst` asks: on top or on a
-- row after a page came or went, else at an `Output`'s end it follows.
local function place_cursors(buffer: greed.Buffer, drawn: core.UiView, inst: Instance)
	local place = inst.place
	inst.place = nil
	local line: number? = nil
	if place == "top" then
		line = 0
	elseif place then
		line = drawn:line_of(function(value: any): boolean
			return compile.name_of(inst, value) == place
		end) or 0
	end
	local pos = if line then buffer:line_start(line) else nil
	if inst.follow then
		local ends = drawn:spots("ui-block.output-end")
		if #ends > 0 then
			pos = ends[#ends].from
		end
	end
	if pos then
		for _, view in buffer:views() do
			view:set_cursor(pos)
		end
	end
end

--- Shows `source` in `buffer`, which it takes over: what's pressed there
--- works, and it's drawn again as its state changes. `origin` is where its
--- permissions are kept ("agent", "saved:NAME", "file:PATH"). With `inst`,
--- it shows that block, as a Markdown document does, sharing its state;
--- that block's own `redraw` then draws the buffer again.
function M.mount(
	buffer: greed.Buffer,
	source: string,
	opts: { origin: string?, inst: Instance? }?
): Shown
	local view: core.UiView
	local given = opts and opts.inst
	local inst = given
		or compile.instance(source, opts and opts.origin or "ui", function()
			if view then
				view:soon()
			end
		end)
	local bound = ""
	view = ui.mount(buffer, function()
		return compile.node(inst)
	end, {}, {
		key = function(value: any): string
			return compile.name_of(inst, value) or key_of(value)
		end,
		ns = "ui-block",
		after = function(drawn: core.UiView)
			-- The block's keys, bound again only when they change.
			local keys: { [string]: string } = {}
			for _, k in inst.keys do
				keys[k.key] = "ui-key"
			end
			local names: { string } = {}
			for name in keys do
				table.insert(names, name)
			end
			table.sort(names)
			local now = table.concat(names, " ")
			if now ~= bound then
				if keys[":"] and not string.find(` {bound} `, " : ", 1, true) then
					greed.echo(
						"this block binds :, so the command line opens once you leave it (q)"
					)
				end
				bound = now
				drawn:bind(keys)
			end
			place_cursors(buffer, drawn, inst)
			for _, shown_in in buffer:views() do
				show_bar(shown_in, drawn, inst)
			end
		end,
	})
	local old = showing[buffer:id()]
	if old and old.own then
		forget(old.inst)
	end
	local shown: Shown = {
		inst = inst,
		view = view,
		own = given == nil,
		update = function(text: string)
			if text ~= inst.source then
				inst.source = text
				view:soon()
			end
		end,
	}
	showing[buffer:id()] = shown
	return shown
end

greed.on("buffer.closed", function(event: greed.BufferClosed)
	local shown = showing[event.id]
	if shown then
		if shown.own then
			forget(shown.inst)
		end
		showing[event.id] = nil
	end
end)

-- A block nothing shows any more, its float closed, stops what it reads
-- and runs.
greed.on("view.closed", function()
	for id, shown in showing do
		local buffer = greed.buffer(id)
		if shown.own and (buffer == nil or not buffer:valid() or #buffer:views() == 0) then
			forget(shown.inst)
			showing[id] = nil
		end
	end
end)

greed.on("selection.changed", function(event: greed.SelectionChanged)
	if not event.view:valid() then
		return
	end
	local shown = showing[event.view:buffer():id()]
	if shown then
		show_bar(event.view, shown.view, shown.inst)
	end
end)

-- Buffers whose text a preview shows, by id: the previews.
local previewing: { [number]: { Shown } } = {}

greed.on("buffer.changed", function(event: greed.BufferChanged)
	local list = previewing[event.buffer:id()]
	if list == nil then
		return
	end
	local text = event.buffer:text()
	for i = #list, 1, -1 do
		if list[i].inst.gone then
			table.remove(list, i)
		else
			list[i].update(text)
		end
	end
end)

--- Opens `source` in a float (or, with `where = "pane"`, a pane beside
--- the focused one) titled `title`. Gives what's shown.
function M.open(source: string, opts: OpenOptions?): (Shown, greed.View)
	local o: OpenOptions = opts or {}
	local buffer = greed.create_buffer(KIND, "", { readonly = true })
	buffer:set_line_numbers(false)
	local shown_view: greed.View
	if o.where == "pane" then
		-- From a float or a panel (an agent's chat), beside the tab's pane.
		local beside = greed.view()
		if not beside:is_pane() then
			beside = greed.tab.current().active
		end
		shown_view = beside:split("right", buffer)
	else
		shown_view = greed.float(buffer, { title = o.title or "ui", width = "70%", height = "70%" })
	end
	-- Opened from a chat's box, say: a block is read-only, so keys move.
	if greed.view():id() == shown_view:id() then
		greed.mode.set(core.style.home())
	end
	local shown = M.mount(buffer, source, { origin = o.origin, inst = o.inst })
	shown.inst.close = function()
		if shown_view:valid() then
			close_view(shown_view)
		end
	end
	return shown, shown_view
end

--- Adds the component `name` for blocks to use. `def` gets the element's
--- attributes and its children, drawn. It's your plugin's code and the
--- attributes are the block's, so check what they ask for.
---
--- ```luau
--- ui.component("Pill", function(props, children)
---   return core.ui.line({ core.ui.span(` {props.text} `, "ui.chip") })
--- end)
--- ```
function M.component(name: string, def: compile.Definition)
	compile.define(name, def)
end

-- `source`, from `origin`, drawn once without reading or running anything:
-- its mistakes and what it would run.
local function dry(source: string, origin: string): Instance
	local inst = compile.instance(source, origin, function() end)
	inst.gone = true
	inst.dry = true
	compile.node(inst).lay(80)
	return inst
end

--- What `source` from `origin` would run that you'd be asked about.
function M.asks(source: string, origin: string): { { text: string, shown: string } }
	return dry(source, origin).asks
end

--- What's wrong with `source` as a block: what isn't Luau, and what goes
--- wrong drawing it once (without reading its data).
function M.check(source: string): { string }
	local inst = dry(source, "check")
	local out: { string } = {}
	for _, p in inst.problems do
		if not table.find(out, p) then
			table.insert(out, p)
		end
	end
	-- A block isn't HTML: text is read as written, so `&lt;` reaches a
	-- command or the script as those four characters.
	local entity = string.match(source, "&[lg]t;") or string.match(source, "&amp;")
	if entity then
		local plain = ({ ["&lt;"] = "<", ["&gt;"] = ">", ["&amp;"] = "&" })[entity]
		table.insert(out, `{entity} is read as written, not as HTML: write {plain} itself`)
	end
	return out
end

--- What's wrong with a block being shown, as it runs: `check`'s mistakes,
--- and data that failed to read or waits for Allow, and output that failed.
function M.troubles(shown: Shown): { string }
	return compile.troubles(shown.inst)
end

--- What each `Data` of a block being shown read: columns and first rows.
function M.reads(shown: Shown): { string }
	return compile.reads(shown.inst)
end

--- A piece of Markdown text: prose, or a ```ui fence's block (`ui`), and
--- whether the fence was closed yet.
export type Piece = { text: string, ui: boolean, closed: boolean }

--- `text`, Markdown, cut at its ```ui fences: an agent's answer, as it
--- streams in, a fence still open at the end a block too.
function M.split(text: string): { Piece }
	local out: { Piece } = {}
	local prose: { string } = {}
	local block: { string }? = nil
	local function flush_prose()
		if #prose > 0 then
			table.insert(out, { text = table.concat(prose, "\n"), ui = false, closed = true })
			prose = {}
		end
	end
	for _, line in string.split(text, "\n") do
		if block then
			-- Models close a block at the end of its last line too: `}```.
			local last = string.match(line, "^(.-)```%s*$")
			if last then
				if string.match(last, "%S") then
					table.insert(block, last)
				end
				table.insert(out, { text = table.concat(block, "\n"), ui = true, closed = true })
				block = nil
			else
				table.insert(block, line)
			end
		elseif string.match(line, "^%s*```ui%s*$") or string.match(line, "^%s*```ui%s") then
			flush_prose()
			block = {}
		else
			table.insert(prose, line)
		end
	end
	if block then
		table.insert(out, { text = table.concat(block, "\n"), ui = true, closed = false })
	end
	flush_prose()
	return out
end

-- Blocks drawn inside something else (an agent's answer), by where.
local inline: { [string]: Instance } = {}

--- The block `source` as a node to draw inside another view, like an
--- agent's answer in its chat: its state is kept under `key` (where it is),
--- and `redraw` draws the view again when it changes. Until it's `closed`,
--- written to its end, it says it's coming: half a script doesn't run. Its
--- permissions are kept under `origin` ("agent"). Gives a version that
--- changes whenever its drawing would, and what draws it, for
--- `core.ui.keyed`.
function M.inline(
	key: string,
	source: string,
	closed: boolean,
	origin: string,
	redraw: () -> ()
): (string, () -> core.UiNode)
	if not closed then
		local _, lines = string.gsub(source, "\n", "")
		return `coming|{lines}`,
			function()
				return ui.line({ ui.span(`… writing an interface, {lines + 1} lines`, "comment") })
			end
	end
	local inst = inline[key]
	if inst == nil then
		local made: Instance
		made = compile.instance(source, origin, function()
			made.rev += 1
			redraw()
		end)
		inst = made
		inline[key] = made
	end
	local shown: Instance = inst
	if shown.source ~= source then
		shown.source = source
		shown.rev += 1
	end
	return `{shown.rev}`, function()
		return compile.node(shown)
	end
end

--- Forgets the inline blocks whose keys start with `prefix`, as a chat
--- that showed them closes.
function M.forget(prefix: string)
	for key, inst in inline do
		if string.sub(key, 1, #prefix) == prefix then
			forget(inst)
			inline[key] = nil
		end
	end
end

-- Saved blocks: a `.ui.luau` file each, whose first line says its title,
-- its key and where it opens. Each is a command, `ui-NAME`.

local EXTENSION = ".ui.luau"

local bound: { [string]: string } = {}

-- The leader's group saved blocks' keys go in, so they don't take the
-- leader's own keys.
local GROUP = "U"

--- The keys after the leader that a saved block's `key` means: "o",
--- "space o" and "space U o" are all `U o`.
function M.saved_keys(key: string): string
	local bare = string.gsub(key, "^space%s+", "")
	bare = string.gsub(bare, `^{GROUP}%s+`, "")
	return `{GROUP} {bare}`
end

local function register(name: string, path: string)
	local text = greed.fs.read(path)
	if text == nil then
		return
	end
	local settings = compile.settings(text)
	local title = settings.title or name
	greed.command({
		name = `ui-{name}`,
		doc = `Open the saved ui block {title}`,
		run = function()
			local now = greed.fs.read(path) or text
			M.open(now, { title = title, where = settings.where, origin = `saved:{name}` })
		end,
	})
	local old = bound[name]
	if old and old ~= settings.key then
		greed.keymap.unbind({ layer = "leader" }, { old })
		bound[name] = nil
	end
	local key = settings.key
	if key and key ~= "" then
		local keys = M.saved_keys(key)
		greed.keymap.bind({ layer = "leader" }, { [keys] = `ui-{name}` })
		bound[name] = keys
	end
end

-- What `key` on the leader runs already, besides block `name`'s own: the
-- command, or the start of longer sequences.
local function leader_taken(key: string, name: string): string?
	for _, binding in greed.keymap.find() do
		local keys = binding.keys
		if
			binding.layer == "leader"
			and binding.command ~= `ui-{name}`
			and (keys == key or string.sub(keys, 1, #key + 1) == key .. " ")
		then
			return if keys == key then binding.command else `keys starting {keys}`
		end
	end
	return nil
end

-- Letters free for saved blocks, for when the one asked for isn't.
local function free_leader_keys(): string
	local free: { string } = {}
	for code = string.byte("a"), string.byte("z") do
		local key = string.char(code)
		if leader_taken(M.saved_keys(key), "") == nil then
			table.insert(free, key)
		end
	end
	return if #free > 0 then table.concat(free, " ") else "none"
end

-- Lets what `source` runs and was let run under `from` run under `origin`
-- too, so a block saved after it was tried doesn't ask again.
local function keep_allowed(source: string, from: string, origin: string)
	local kept: { string } = {}
	for _, text in dry(source, from).wants do
		if blocks.approved(from, text) then
			table.insert(kept, text)
		end
	end
	if #kept > 0 then
		blocks.approve(origin, kept)
	end
end

--- Saves `source` as `name` (letters, digits and dashes): a file in the
--- config folder's `ui/`, and the command `ui-NAME` opening it, bound to
--- `key` under `space U` if given ("o" is `space U o`). Gives the file's
--- path, or nil and why.
function M.save(name: string, source: string, opts: SaveOptions?): (string?, string?)
	if not string.match(name, "^[%w][%w%-]*$") then
		return nil, "a saved block's name is letters, digits and dashes"
	end
	local o: SaveOptions = opts or {}
	local key = o.key
	if key and key ~= "" then
		local keys = M.saved_keys(key)
		local taken = leader_taken(keys, name)
		if taken then
			return nil,
				`space {keys} runs {taken} already; pick a free one (free: {free_leader_keys()}) or none`
		end
	end
	local dir = saved_dir()
	if dir == nil then
		return nil, "there's no config folder to save it in"
	end
	local settings = compile.settings(source)
	settings.title = o.title or settings.title or name
	settings.key = o.key or settings.key
	settings.where = o.where or settings.where
	greed.fs.mkdir(dir)
	local path = `{dir}/{name}{EXTENSION}`
	local ok, err = greed.fs.write(
		path,
		-- As Luau has it, for the editors and checkers that read the file.
		compile.with_settings(script.mended(source), settings)
	)
	if not ok then
		return nil, err
	end
	if o.from then
		keep_allowed(source, o.from, `saved:{name}`)
	end
	if o.allow and #o.allow > 0 then
		blocks.approve(`saved:{name}`, o.allow)
	end
	register(name, path)
	return path, nil
end

--- The saved blocks' names.
function M.saved(): { string }
	local dir = saved_dir()
	local out: { string } = {}
	local entries = if dir then greed.fs.list(dir) else nil
	if entries then
		for _, entry in entries do
			local name = string.sub(entry.name, 1, -#EXTENSION - 1)
			if name ~= "" and entry.name == name .. EXTENSION then
				table.insert(out, name)
			end
		end
	end
	table.sort(out)
	return out
end

--- Makes each saved block a command again, as at startup.
function M.load_saved()
	local dir = saved_dir()
	if dir == nil then
		return
	end
	for _, name in M.saved() do
		register(name, `{dir}/{name}{EXTENSION}`)
	end
end

M.load_saved()

greed.command({
	name = "ui-preview",
	doc = "Open the buffer as a live ui block in a float, drawn again as you edit it",
	run = function(ctx)
		local buffer = ctx.buffer
		local path = buffer:path()
		local shown = M.open(buffer:text(), {
			title = if path then string.match(path, "[^/]+$") else "ui",
			origin = if path then `file:{path}` else "ui",
		})
		local list = previewing[buffer:id()] or {}
		previewing[buffer:id()] = list
		table.insert(list, shown)
	end,
})

greed.command({
	name = "ui-save",
	doc = "Save the buffer as a ui block you open with :ui-NAME, and a key if given",
	args = {
		{ name = "name", doc = "What it's called: letters, digits and dashes" },
		{ name = "key", doc = 'The key opening it under space U, like "o"', optional = true },
	},
	run = function(ctx)
		local name = ctx.args[1]
		if name == nil then
			greed.echo("ui-save NAME [KEY]")
			return
		end
		local path, why = M.save(name, ctx.buffer:text(), { key = ctx.args[2] })
		greed.echo(if path then `saved: :ui-{name}` else `ui-save: {why}`)
	end,
})

greed.command({
	name = "ui-close",
	doc = "Go back from a ui block's page, else close it",
	run = function(ctx)
		if ctx.buffer:kind() ~= KIND then
			return
		end
		local shown = showing[ctx.buffer:id()]
		if shown and #shown.inst.stack > 0 then
			compile.back(shown.inst)
		else
			close_view(ctx.view)
		end
	end,
})

greed.command({
	name = "ui-key",
	doc = "Run what the ui block binds to the key pressed, on the table row under the cursor",
	run = function(ctx)
		local shown = showing[ctx.buffer:id()]
		if shown == nil then
			return
		end
		local value = shown.view:value_on(ctx.buffer:line_of(ctx.view:cursor()))
		local row = if compile.name_of(shown.inst, value) then value else nil
		compile.press_key(shown.inst, ctx.keys or ctx.char or "", row)
	end,
})

greed.keymap.bind({ kind = KIND }, { q = "ui-close", esc = "ui-close" })

-- A plain table's rows are things to act on like any other (`space .`,
-- an agent's `act`): their kind is "ui-row", named by the block and the
-- row's `key=` columns, and their actions are the block's keys that work
-- on a row, the ones whose `on=` takes one, by their labels.
local ROW = "ui-row"

-- The block showing the row named `name`, and the row.
local function row_named(name: string): (Shown?, { [string]: any }?)
	for _, shown in showing do
		local row = shown.inst.named[name]
		if row then
			return shown, row
		end
	end
	return nil, nil
end

-- The block showing the row `target` is, and the row.
local function row_of(target: core.Target): (Shown?, { [string]: any }?)
	return row_named(if target.id then string.sub(target.id, #ROW + 2) else "")
end

-- The key of `inst` labelled `label` that works on a row.
local function row_key(inst: compile.Instance, label: string): compile.BlockKey?
	for _, k in inst.keys do
		if k.label == label and not k.hidden and k.on_row then
			return k
		end
	end
	return nil
end

-- Labels there's an action for already.
local acted: { [string]: boolean } = {}

-- Makes each of `inst`'s keys that work on a row an action on its rows,
-- shared by every block with a key so labelled.
local function row_actions(inst: compile.Instance)
	for _, k in inst.keys do
		local label = k.label
		if not acted[label] and row_key(inst, label) then
			acted[label] = true
			core.actions.action({
				kind = ROW,
				name = label,
				doc = `What {k.key} does in the block`,
				offers = function(target: core.Target): boolean
					local shown = row_of(target)
					return shown ~= nil and row_key(shown.inst, label) ~= nil
				end,
				run = function(target: core.Target)
					local shown, row = row_of(target)
					local found = if shown then row_key(shown.inst, label) else nil
					if shown and found then
						compile.press_key(shown.inst, found.key, row)
					end
				end,
			})
		end
	end
end

-- The row named `name` as an object.
local function row_object(shown: Shown, name: string, row: { [string]: any }): core.Object
	row_actions(shown.inst)
	return {
		kind = ROW,
		id = `{ROW}:{name}`,
		label = string.match(name, ":row:(.*)$") or name,
		value = row,
		buffer = shown.view.buffer,
	}
end

core.objects.kind({
	name = ROW,
	doc = "A row of a table a ui block shows; its actions are the block's keys",
	get = function(key: string): core.Object?
		local shown, row = row_named(key)
		return if shown and row then row_object(shown, key, row) else nil
	end,
	list = function(): { core.Object }
		local out: { core.Object } = {}
		for _, shown in showing do
			for _, name in shown.inst.order do
				local row = shown.inst.named[name]
				if row then
					table.insert(out, row_object(shown, name, row))
				end
			end
		end
		return out
	end,
})

core.actions.finder({
	name = ROW,
	find = function(view, range)
		local shown = showing[view:buffer():id()]
		if shown == nil then
			return nil
		end
		local row = shown.view:value_on(view:buffer():line_of(range.head))
		local name = compile.name_of(shown.inst, row)
		if name == nil then
			return nil
		end
		local ui_row = core.objects.target(row_object(shown, name, row))
		-- A row its source knows (a pod) is that first, with its actions.
		local thing = shown.inst.things[name]
		if thing == nil then
			return { ui_row }
		end
		local found: { core.Target } = {
			{
				kind = thing.kind,
				label = thing.label,
				value = thing.value,
				id = thing.id,
				buffer = shown.view.buffer,
			},
			ui_row,
		}
		return found
	end,
})

require("@self/tools")(M)
require("@self/fences")(M.open)

return M
