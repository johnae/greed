-- ```ui fences in Markdown: the block drawn under its fence, its text
-- folded away (shown dimmed while the cursor's on its first line). Enter
-- on that line opens it live in a float, where its widgets work; the
-- drawing in the document follows what you do there.
--
--     ```ui
--     state({ n = 1 })
--     return {
--       Button({ "Count", on = function() state.n += 1 end }),
--       Value({ of = state.n }),
--     }
--     ```

local greed = require("@greed")
local core = require("@core")
local markdown = require("@markdown")
local compile = require("./compile")

type Structure = markdown.Structure
type Code = markdown.Code

export type Open = (source: string, opts: any) -> (any, greed.View)

return function(open: Open)
	-- Each document's blocks, by the line their fence opens on, and the
	-- float showing one live, if one does.
	local shown: { [number]: { [number]: { inst: compile.Instance, view: greed.View? } } } = {}

	greed.on("buffer.closed", function(event: greed.BufferClosed)
		local blocks = shown[event.id]
		if blocks then
			for _, one in blocks do
				one.inst.gone = true
				compile.stop(one.inst)
			end
		end
		shown[event.id] = nil
	end)

	-- The block whose fence opens on `line` of `buffer`, its text now.
	local function block_of(buffer: greed.Buffer, code: Code, text: string): compile.Instance
		local blocks = shown[buffer:id()]
		if blocks == nil then
			blocks = {}
			shown[buffer:id()] = blocks
		end
		local one = blocks[code.open]
		if one == nil then
			local path = buffer:path()
			local made = { inst = nil :: any, view = nil :: greed.View? }
			made.inst = compile.instance(text, if path then `file:{path}` else "ui", function()
				markdown.redraw(buffer)
				local view = made.view
				if view and view:valid() then
					local live = core.ui.of(view:buffer())
					if live then
						live:soon()
					end
				end
			end)
			blocks[code.open] = made
			one = made
		end
		local found = one :: { inst: compile.Instance, view: greed.View? }
		found.inst.source = text
		return found.inst
	end

	local function draw_block(buffer: greed.Buffer, s: Structure, code: Code, out: { greed.Mark })
		if code.lang ~= "ui" then
			return
		end
		local text = buffer:slice(code.code_from, code.code_to)
		local inst = block_of(buffer, code, text)
		local open_from = s.starts[code.open + 1]
		local open_to = open_from + #s.lines[code.open + 1]
		table.insert(out, {
			from = open_from,
			to = open_to,
			style = "markdown.marker",
			text = "▣ ui · enter opens it",
			conceal = true,
			reveal = "auto" :: "auto",
			action = "ui-fence-open",
		})
		local last = if code.closed then code.close - 1 else code.close
		if last > code.open then
			table.insert(out, {
				from = open_from,
				to = buffer:line_end(last),
				style = "markdown.marker",
				fold = true,
				peek = true,
			})
		end
		if not code.closed then
			return
		end
		local laid = compile.node(inst).lay(core.ui.width(buffer))
		local close_from = s.starts[code.close + 1]
		local close_to = close_from + #s.lines[code.close + 1]
		table.insert(out, {
			from = close_from,
			to = close_to,
			style = "markdown.marker",
			text = "",
			conceal = true,
			reveal = "auto" :: "auto",
		})
		table.insert(
			out,
			{ from = close_from, to = close_to, style = "", lines = core.ui.pieces(laid) }
		)
	end

	markdown.conceal({
		ns = "ui-fences",
		wants = markdown.drawn,
		draw = function(
			buffer: greed.Buffer,
			s: Structure,
			first: number,
			last: number
		): { greed.Mark }
			local out: { greed.Mark } = {}
			for _, code in s.code do
				if code.open >= first and code.open <= last then
					draw_block(buffer, s, code, out)
				end
			end
			return out
		end,
	})

	-- The ui fence at the cursor, if any.
	local function at(buffer: greed.Buffer, pos: number): Code?
		local line = buffer:line_of(pos)
		for _, code in markdown.structure(buffer).code do
			if code.lang == "ui" and line >= code.open and line <= code.close then
				return code
			end
		end
		return nil
	end

	greed.command({
		name = "ui-fence-open",
		doc = "Open the ui block at the cursor in a Markdown document live, in a float",
		run = function(ctx)
			local buffer = ctx.buffer
			local code = at(buffer, ctx.view:cursor())
			if code == nil then
				greed.echo("there's no ui block here")
				return
			end
			local text = buffer:slice(code.code_from, code.code_to)
			local inst = block_of(buffer, code, text)
			local _, view = open(text, { title = "ui", inst = inst })
			local one = (shown[buffer:id()] :: any)[code.open]
			one.view = view
		end,
	})
end
