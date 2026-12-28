-- The config the demos run with: a fresh Greed in its own warm theme, to
-- match greed.rs, with pills on the status line, a little bigger to read in
-- a video, and nothing of the machine it's recorded on.
local greed = require("@greed")

require("@theme").use("greed")
greed.option.set("statusline-pills", true)
greed.option.set("gui-font-size", 17)
require("@statusline").remove("host")

-- Always the same morning, so the notes' agenda, due dates and the mail
-- list's times record the same each time; the clock still runs from there.
local core = require("@core")
local started = os.time()
local morning = os.time({ year = 2026, month = 10, day = 21, hour = 9, min = 30 })
core.dates.set_clock(function(): number
	return morning + os.time() - started
end)

-- Hoard's home fits the recording's 800 pixels with five recent notes.
require("@hoard").home.RECENT = 5

-- The agent demo's model, scripted.
require("@self/model")

-- Reading the demo cluster needs no asking, nor do the tests: kubectl get
-- and kubectl logs, and cargo test, with nothing else on the line.
require("@acp").policy(function(_, permission): string?
	local line = permission.command or ""
	if permission.kind ~= "execute" or string.find(line, "[;&|`$<>\n]") then
		return nil
	end
	if
		string.match(line, "^kubectl get ") == nil
		and string.match(line, "^kubectl logs ") == nil
		and string.match(line, "^kubectl %-n %l+ get ") == nil
		and string.match(line, "^cargo test ") == nil
	then
		return nil
	end
	for _, option in permission.options do
		if option.kind == "allow_once" then
			return option.id
		end
	end
	return nil
end)

-- The phone's recording: the page served, and machines with made-up names.
if greed.fs.stat(`{greed.fs.dirs().config}/phone.luau`) then
	require("@self/phone")
end
