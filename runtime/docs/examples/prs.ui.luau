-- ui block: title="Pull requests" where="float"
-- The repository's open pull requests, over GitHub's gh.
state({ show = "", number = 0, q = "" })

local prs = Data({ id = "prs", every = "60s",
	command = "gh pr list --limit 50 --search @show --json number,title,headRefName,isDraft,reviewDecision" })

-- A key that does `act` with the pull request under the cursor.
local function on_pr(bind, label, act)
	Key({ bind = bind, label = label, on = function(row)
		state.number = row.number
		act()
	end })
end

on_pr("enter", "diff", function() push("diff") end)
on_pr("c", "checks", function() push("checks") end)
on_pr("o", "open in browser", function() run("open") end)
on_pr("a", "approve", function() run("approve") end)
Key({ bind = "/", label = "filter", on = function() ask("q", "filter") end })

Run({ id = "open", where = "quiet", command = "gh pr view @number --web" })
Run({ id = "approve", where = "quiet", confirm = `Approve #{state.number}?`, command = "gh pr review @number --approve" })

Page({ id = "diff", Output({ id = "diff", language = "diff", command = "gh pr diff @number" }) })
Page({ id = "checks",
	Heading({ `Checks of #{state.number}`, level = 2 }),
	-- gh fails when a check did, with the checks printed all the same.
	Output({ id = "checks", command = "gh pr checks @number || true" }),
})

return {
	Keys({ columns = 3 }),
	Choice({ bind = "show", columns = 3, options = {
		{ value = "", label = "all" },
		{ value = "author:@me", label = "mine" },
		{ value = "review-requested:@me", label = "waiting for me" },
	} }),
	Table({ of = prs, plain = true, key = "number", filter = state.q,
		columns = "number,title,headRefName,reviewDecision",
		tone = function(row)
			return if row.isDraft then "dim"
				elseif row.reviewDecision == "APPROVED" then "good"
				elseif row.reviewDecision == "CHANGES_REQUESTED" then "warn"
				else ""
		end }),
}
