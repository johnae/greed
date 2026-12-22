-- ui block: title="jj" where="float"
state({ rev = "@", q = "", bm = "" })
local log = Data({ id = "log", every = "10s", command = "jj log -r 'ancestors(@, 30)'" })
local bms = Data({ id = "bms", command = "jj bookmark list" })

-- A key that does `act` on the change under the cursor.
local function on_change(bind, label, act)
	Key({ bind = bind, label = label, on = function(row)
		state.rev = row.CHANGE
		act()
	end })
end

Key({ bind = "/", label = "filter", on = function() ask("q", "filter") end })
on_change("enter", "diff", function() push("diff") end)
on_change("d", "describe", function() edit("describe") end)
on_change("n", "new on it", function() run("new") end)
on_change("s", "squash into parent", function() run("squash") end)
on_change("a", "abandon", function() run("abandon") end)
on_change("B", "set bookmark", function()
	ask("bm", "bookmark name")
	run("bmset")
end)
Key({ bind = "b", label = "bookmarks", on = function() push("bms") end })
Key({ bind = "p", label = "push", on = function() run("push") end })

Edit({ id = "describe", of = "jj log -r @rev --no-graph -T description", command = "jj describe -r @rev --stdin" })
Run({ id = "new", where = "quiet", command = "jj new @rev" })
Run({ id = "squash", where = "quiet", confirm = `Squash {state.rev} into its parent?`, command = "jj squash -r @rev" })
Run({ id = "abandon", where = "quiet", confirm = `Abandon {state.rev}?`, command = "jj abandon @rev" })
Run({ id = "bmset", where = "quiet", confirm = `Point bookmark {state.bm} at {state.rev}?`, command = "jj bookmark set @bm -r @rev" })
Run({ id = "push", where = "quiet", confirm = "Push to git remote?", command = "jj git push --allow-new" })

Page({ id = "diff", Output({ id = "diff", language = "diff", command = "jj diff --git -r @rev" }) })
Page({ id = "bms",
	Heading({ "Bookmarks", level = 2 }),
	Key({ bind = "enter", label = "diff", on = function(row)
		state.rev = row.CHANGE
		push("diff")
	end }),
	Table({ of = bms, plain = true, key = "NAME", columns = "NAME,CHANGE,STATUS,DESCRIPTION" }),
})

return {
	Keys({ columns = 3, always = true }),
	Table({ of = log, plain = true, key = "CHANGE", columns = "CHANGE,DESCRIPTION", filter = state.q,
		tone = function(row) return if row.AT == "@" then "accent" else "" end }),
}
