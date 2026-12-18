-- The drawer: panels on the left, one under the other in one column, that
-- `space e` opens and closes together. The `drawer` option says which and
-- in what order, like "files agents"; plugins add sections with `section`,
-- as the file tree adds `files` and the agents their list.

local greed = require("@greed")
local registry = require("./registry")
local search_box = require("./search_box")
local text = require("./text")

greed.option.define({
	name = "drawer",
	doc = "The sections space e opens on the left, top to bottom: files, agents, chat, mail and those plugins add",
	default = "files",
})

--- A part of the drawer, from the plugin that has it.
export type Section = {
	--- Opens it with `drawer.panel` if it isn't open in this project, or
	--- brings it up to date if it is.
	open: () -> (),
	--- Its view in this project, if it's open.
	view: () -> greed.View?,
}

local M = {}

--- How wide the drawer is, in cells, until you drag its edge.
M.WIDTH = 32

local sections: { [string]: Section } = {}

--- Adds a section the `drawer` option can name. It goes when the plugin
--- adding it does.
function M.section(name: string, section: Section)
	assert(string.match(name, "^[%w%-]+$"), "a section's name is letters, digits and -")
	greed.plugin.cleanup(registry.set(sections, name, section))
end

-- Each section's title as the drawer shows it, by its view's id, for a
-- filter to go beside.
local titles: { [number]: string } = {}

greed.on("view.closed", function(event)
	titles[event.view] = nil
end)

-- A section's title and label as the drawer shows them: in capitals, the
-- label cut to leave the title room.
local function heading(title: string?, label: string?): (string?, string?)
	if title == nil then
		return nil, nil
	end
	local room = M.WIDTH - text.width(title) - 4
	local shown = if label and room > 1 then string.upper(text.clip(label, room)) else nil
	return string.upper(title), shown
end

--- Shows `buffer` in the drawer, under the sections open already, its
--- `label` (like a count) at the right end of its title. With a `height`,
--- it keeps that many rows while other sections are open; with `fit`, no
--- more than its lines. `/` in it filters it (`drawer-filter`), unless
--- `filter` is false because `/` means something else there.
function M.panel(
	buffer: greed.Buffer,
	spec: {
		title: string?,
		label: string?,
		focus: boolean?,
		height: (number | string)?,
		fit: boolean?,
		filter: boolean?,
	}
): greed.View
	local title, label = heading(spec.title, spec.label)
	local view = greed.panel(buffer, {
		side = "left",
		width = M.WIDTH,
		stack = "drawer",
		title = title,
		label = label,
		focus = spec.focus,
		height = spec.height,
		fit = spec.fit,
	})
	if title then
		titles[view:id()] = title
	end
	if spec.filter ~= false and title then
		view:set_keys({ ["/"] = "drawer-filter" })
	end
	return view
end

--- Changes the label at the right end of the drawer section `view`'s
--- title, `title` being the one it has.
function M.label(view: greed.View, title: string, label: string?)
	local _, shown = heading(title, label)
	view:set_label(shown)
end

-- The sections the option names that are there, in its order.
local function listed(): { Section }
	local out = {}
	for _, name in text.fields(tostring(greed.option.get("drawer") or "")) do
		local section = sections[name]
		if section then
			table.insert(out, section)
		end
	end
	return out
end

--- Opens the sections the `drawer` option names and moves to the first;
--- from inside the drawer, closes them.
function M.toggle()
	local all = listed()
	local focus = greed.view()
	for _, section in all do
		if section.view() == focus then
			for _, open in all do
				local view = open.view()
				if view then
					view:close()
				end
			end
			return
		end
	end
	for _, section in all do
		section.open()
	end
	local first = all[1] and all[1].view()
	if first then
		first:focus()
	end
end

greed.command({
	name = "drawer",
	doc = "Open the drawer's sections on the left and move to them, or close them from inside",
	run = M.toggle,
})

--- Folds the section you're in to its title, moving to the next one open,
--- or unfolds it.
function M.fold()
	local all = listed()
	local focus = greed.view()
	for i, section in all do
		if section.view() == focus then
			local folded = not focus:folded()
			if not folded then
				focus:set_folded(false)
				return
			end
			-- The last one open doesn't fold: you go back to the tab, unless
			-- it's alone.
			if not focus:set_folded(true) then
				if #all > 1 then
					greed.tab.current().active:focus()
				end
				return
			end
			for step = 1, #all - 1 do
				local other = all[(i - 1 + step) % #all + 1].view()
				if other and not other:folded() then
					other:focus()
					return
				end
			end
			return
		end
	end
end

greed.command({
	name = "drawer-fold",
	doc = "Fold the drawer's section you're in to its title, or unfold it",
	run = M.fold,
})

--- Filters the section you're in as you type, keeping the lines with every
--- word, the filter beside its title; esc shows every line again.
function M.filter()
	local view = greed.view()
	local title = titles[view:id()]
	if title == nil then
		return
	end
	local typed = view:filter() or ""
	local function show(text: string?)
		typed = text or ""
		local filter = if typed ~= "" then typed else nil
		if filter then
			-- The cursor's line would show anyway, so it goes to one kept.
			local buffer = view:buffer()
			local kept = buffer:kept_lines(filter)
			local line = buffer:line_of(view:cursor())
			if kept[1] and not table.find(kept, line) then
				view:set_cursor(buffer:line_start(kept[1]))
			end
		end
		view:set_filter(filter)
		view:set_title(if filter then `{title}  / {filter}` else title)
	end
	search_box.open({
		title = `Filter {string.lower(title)}`,
		text = typed,
		count = function(): (number?, string?)
			if typed == "" then
				return nil, nil
			end
			local buffer = view:buffer()
			local kept = #buffer:kept_lines(typed)
			return kept, `{kept} of {buffer:line_count()}`
		end,
		on_change = show,
		on_submit = show,
		on_cancel = function()
			show(nil)
		end,
	})
end

greed.command({
	name = "drawer-filter",
	doc = "Filter the drawer's section you're in as you type",
	run = M.filter,
})

greed.keymap.bind({ layer = "leader" }, { e = "drawer", E = "drawer-fold" })

return M
