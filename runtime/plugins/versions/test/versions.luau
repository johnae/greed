local test = require("@greed/test")
local greed = require("@greed")
local versions = require("@versions")

local function info(t: test.TestContext, over: { [string]: any }?): versions.Info
	local made: any = {
		session = "john",
		theirs = "0.1.1",
		ours = "0.1.3",
		unsaved = {},
		busy = {},
		old = true,
		answer = `{t:tempdir()}/answer`,
	}
	local extra: { [string]: any } = over or {}
	for key, value in extra do
		made[key] = value
	end
	return made
end

test("the page says which versions and what's at stake, with a button for each choice", function(t)
	local asked = info(t, { unsaved = { "notes.md", "src/main.rs" }, busy = { "cargo test" } })
	local text = versions.text(asked)
	assert(string.find(text, "**john** runs Greed 0.1.1, and this is Greed 0.1.3", 1, true), text)
	assert(string.find(text, "unsaved changes in `notes.md` and `src/main.rs`", 1, true), text)
	assert(string.find(text, "Still running in it: `cargo test`", 1, true), text)
	assert(
		string.find(
			text,
			'button="1  End it, losing those changes, and start Greed 0.1.3"',
			1,
			true
		),
		text
	)
	assert(
		string.find(text, 'button="2  Open it with Greed 0.1.1, to save your work first"', 1, true),
		text
	)
	assert(string.find(text, 'button="3  Start Greed 0.1.3 beside it', 1, true), text)
	-- Over ssh it says where, and without that version here there's no
	-- opening it with it.
	local remote = versions.text(info(t, { host = "build-box", old = false }))
	assert(string.find(remote, "**john** on build-box", 1, true), remote)
	assert(not string.find(remote, "Open it with", 1, true), remote)
	assert(string.find(remote, 'button="2  Start Greed 0.1.3 beside it', 1, true), remote)
end)

test("a number picks its choice, and esc cancels, writing the answer", function(t)
	t:buffer("|")
	local asked = info(t)
	versions.ask(asked)
	assert(greed.view():buffer():kind() == "versions")
	t:keys("3")
	local answer = greed.fs.read(asked.answer)
	assert(answer == "beside", tostring(answer))
	local again = info(t)
	versions.ask(again)
	t:keys("esc")
	assert(greed.fs.read(again.answer) == "cancel")
end)

test("enter on a button presses it", function(t)
	t:buffer("|")
	local asked = info(t)
	versions.ask(asked)
	-- Shown, as a client shows it, the buttons are drawn; the cursor starts
	-- on the first.
	t:draw(80, 24)
	t:keys("enter")
	t:wait_for(function()
		return greed.fs.read(asked.answer) ~= nil
	end)
	local answer = greed.fs.read(asked.answer)
	assert(answer == "end", tostring(answer))
end)

test("an error the window can't say elsewhere shows on a page, closed with esc", function(t)
	t:buffer("|")
	versions.tell("couldn't attach on eris: refused")
	local buffer = greed.view():buffer()
	assert(buffer:kind() == "versions")
	local text = buffer:text()
	assert(string.find(text, "# Greed can't go on", 1, true), text)
	assert(string.find(text, "couldn't attach on eris: refused", 1, true), text)
	assert(string.find(text, 'button="Close"', 1, true), text)
end)

local function one(name: string, over: { [string]: any }?): versions.Behind
	local made: any = {
		name = name,
		version = "0.6.0",
		build = "aaaa",
		answers = true,
		unsaved = {},
		busy = {},
	}
	local extra: { [string]: any } = over or {}
	for key, value in extra do
		made[key] = value
	end
	return made
end

local function answers(asked: versions.Info): string
	local out: { string } = {}
	for _, choice in versions.choices(asked) do
		table.insert(out, choice.answer)
	end
	return table.concat(out, " ")
end

test(
	"sessions of another build can start again: all, the idle ones, this one, or not now",
	function(t)
		local function about(session: string?, behind: { versions.Behind }): versions.Info
			return info(t, { shows = true, session = session, build = "bbbb", behind = behind })
		end
		local busy = { busy = { "cargo test" } }
		assert(answers(about("a", { one("a") })) == "all leave")
		assert(answers(about("a", { one("a"), one("b") })) == "all end leave")
		assert(answers(about("a", { one("a", busy), one("b") })) == "all idle end leave")
		assert(
			answers(about("a", { one("a"), one("b", busy) })) == "all idle leave",
			"idle is only a"
		)
		assert(
			answers(about("a", { one("a", { answers = false }), one("b") })) == "all idle end leave"
		)
		-- Unsaved changes are never lost: that one isn't offered.
		local unsaved = { unsaved = { "notes.md" } }
		assert(answers(about("a", { one("a", unsaved), one("b") })) == "all leave")
		-- With nothing to restart, it says why.
		local stuck = about("a", { one("a", unsaved) })
		assert(answers(stuck) == "leave")
		local why = versions.text(stuck)
		assert(string.find(why, "# Save to restart", 1, true), why)
		assert(string.find(why, "stays as it is until you save `notes.md`", 1, true), why)
		assert(string.find(why, 'button="1  Open a as it is"', 1, true), why)
		-- Opening one that isn't behind, on a machine where another is.
		local landing = versions.text(about("new", { one("a") }))
		assert(string.find(landing, 'button="2  Not now, open new"', 1, true), landing)

		local asked = about("a", {
			one("a", { busy = { "cargo test" }, keeps = { "htop in a terminal" } }),
			one("b", { keeps = { "vim in a terminal" } }),
			one("c", unsaved),
		})
		local text = versions.text(asked)
		assert(string.find(text, "This is Greed 0.1.3 (build bbbb)", 1, true), text)
		assert(
			string.find(
				text,
				"**a** runs Greed 0.6.0 (build aaaa); stops: `cargo test`; goes on: `htop in a terminal`",
				1,
				true
			),
			text
		)
		assert(string.find(text, "stays as it is until you save `notes.md`", 1, true), text)
		assert(
			string.find(
				text,
				'button="1  Restart a and b with this Greed, stopping one thing"',
				1,
				true
			),
			text
		)
		assert(string.find(text, "`esc` is not now", 1, true), text)
		assert(not string.find(text, 'button="Cancel"', 1, true), text)
		-- `greed restart` opens none, so there's nothing to leave.
		asked = about(nil, { one("a"), one("b") })
		asked.session = nil
		assert(answers(asked) == "all", answers(asked))
		assert(string.find(versions.text(asked), 'button="Cancel"', 1, true) ~= nil)
	end
)

test("esc opens a session that can be shown as it is", function(t)
	t:buffer("|")
	local asked = info(t, { shows = true, behind = { one("john") } })
	versions.ask(asked)
	t:keys("esc")
	local answer = greed.fs.read(asked.answer)
	assert(answer == "leave", tostring(answer))
end)

test("a session that can't be shown can take the others that are behind along", function(t)
	local both = { one("john"), one("work") }
	assert(answers(info(t, { behind = both })) == "end all old beside")
	assert(answers(info(t, { behind = both, unsaved = { "a" } })) == "end old beside")
	assert(answers(info(t, { behind = { one("john") } })) == "end old beside")
end)
