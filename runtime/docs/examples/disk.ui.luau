-- ui block: title="Disk use" where="float"
-- What fills a folder, largest first. enter goes into one, u back up.
state({ dir = ".", q = "" })

local read = Data({ id = "sizes", columns = "KB,PATH", sep = "tab",
	command = "du -k -d 1 -- @dir 2>/dev/null | sort -rn | head -200" })

-- du ends with the folder itself, which is the total.
local total, folders = 0, {}
for _, row in read do
	local kb = tonumber(row.KB) or 0
	if row.PATH == state.dir then
		total = kb
	else
		table.insert(folders, { MB = round(kb / 1024, 1), NAME = string.match(row.PATH, "[^/]+$"), PATH = row.PATH })
	end
end
for _, folder in folders do
	folder.SHARE = `{if total > 0 then round(folder.MB * 1024 * 100 / total) else 0}%`
end

local largest = table.move(folders, 1, math.min(8, #folders), 1, {})

Key({ bind = "enter", label = "go into it", on = function(row) state.dir = row.PATH end })
Key({ bind = "u", label = "up", on = function()
	state.dir = string.match(state.dir, "^(.+)/[^/]+$") or "."
end })
Key({ bind = "/", label = "filter", on = function() ask("q", "filter") end })
Key({ bind = "r", label = "measure again", on = function() refresh() end })

return {
	Line({ Span({ state.dir, tone = "strong" }), if read.loading then "  measuring..." else `  {round(total / 1024, 1)} MB` }),
	Keys({ columns = 4 }),
	#largest > 0 and Chart({ of = largest, kind = "bar", columns = "MB", by = "NAME", height = 8 }),
	Table({ of = folders, plain = true, key = "PATH", columns = "NAME,MB,SHARE", filter = state.q,
		tone = function(row) return if row.MB >= 1024 then "warn" else "" end }),
}
