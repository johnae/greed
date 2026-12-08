local test = require("@greed/test")
local greed = require("@greed")
local operations = require("@operations")
local git = require("@git")

-- Each line's sign, by 0-based line number.
local function signs(): { [number]: string }
	local buffer = greed.view():buffer()
	local out = {}
	for _, mark in buffer:decorations("git") do
		if mark.sign then
			out[buffer:line_of(mark.from)] = mark.sign
		end
	end
	return out
end

test("lines added, changed and removed since what's staged get signs", function(t)
	local dir = t:repo("git", { ["a.txt"] = "one\ntwo\nthree\nfour\n" })
	greed.open(dir .. "/a.txt")
	assert(next(signs()) == nil, "nothing changed yet")
	-- "one" becomes "ONE", "three" goes, and a line is added at the end.
	t:keys("e c O N E esc j j x d g e o n e w esc")
	t:wait(500)
	local s = signs()
	assert(s[0] == "~", "changed: " .. tostring(s[0]))
	assert(s[2] == "-", "removed above: " .. tostring(s[2]))
	assert(s[3] == "+", "added: " .. tostring(s[3]))
	assert(s[1] == nil, "untouched lines have no sign")
end)

test("marks follow typing as it happens, before anything is saved", function(t)
	local dir = t:repo("git", { ["a.txt"] = "one\ntwo\nthree\n" })
	greed.open(dir .. "/a.txt")
	t:wait(500)
	assert(next(signs()) == nil, "nothing changed yet")
	-- Typing a change shows its sign and tint in the file itself within a
	-- moment; no save is made.
	t:keys("j c B esc")
	t:wait(500)
	local s = signs()
	assert(s[1] == "~", "the typed line is marked: " .. tostring(s[1]))
	local buffer = greed.view():buffer()
	for _, mark in buffer:decorations("git") do
		if mark.line then
			assert(buffer:line_of(mark.from) == 1, "the changed line is tinted")
		end
	end
end)

test("space G n and space G p go between changes, space G r puts one back", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\nc\nd\ne\n" })
	greed.open(dir .. "/a.txt")
	t:keys("j c B esc g g 4 j c E esc")
	t:wait(500)
	t:keys("g g space G n")
	t:expect("a\n|B\nc\nd\nE\n")
	t:keys("space G n")
	t:expect("a\nB\nc\nd\n|E\n")
	t:keys("space G p space G r")
	assert(greed.view():buffer():text() == "a\nb\nc\nd\nE\n", greed.view():buffer():text())
end)

test("space G N goes to the last change and space G P to the first", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\nc\nd\ne\n" })
	greed.open(dir .. "/a.txt")
	t:keys("j c B esc g g 4 j c E esc")
	t:wait(500)
	t:keys("space G P")
	t:expect("a\n|B\nc\nd\nE\n")
	t:keys("space G N")
	t:expect("a\nB\nc\nd\n|E\n")
end)

test("a new file in a repository counts as added", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\n" })
	greed.fs.write(dir .. "/new.txt", "x\ny\n")
	greed.open(dir .. "/new.txt")
	t:wait(10)
	local s = signs()
	assert(s[0] == "+" and s[1] == "+", "every line added")
	-- The signs cover no text, so it keeps its highlighting; the lines'
	-- tint styles whole rows, not the text itself.
	for _, mark in greed.view():buffer():decorations("git") do
		if mark.sign then
			assert(mark.from == mark.to, "a sign covers no text")
		end
	end
end)

test("a file whose staged text isn't text, like an image, gets no signs", function(t)
	local dir = t:repo("git", { ["icon.bin"] = "\x89PNG\r\n\x1a\n\0\0" })
	greed.fs.write(dir .. "/icon.bin", "now text\n")
	greed.open(dir .. "/icon.bin")
	t:wait(10)
	assert(next(signs()) == nil)
	assert(#greed.errors() == 0, greed.errors()[1] and greed.errors()[1].message)
end)

test("files outside a repository get no signs", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a\n" })
	greed.open(dir .. "/a.txt")
	t:keys("x c z esc")
	t:wait(500)
	assert(next(signs()) == nil)
end)

test("files in a jj repository but no .git get no signs", function(t)
	if greed.which("jj") == nil then
		return
	end
	local dir = t:repo("jj", { ["a.txt"] = "one\ntwo\n" })
	assert(greed.fs.stat(dir .. "/.jj") and not greed.fs.stat(dir .. "/.git"))
	greed.open(dir .. "/a.txt")
	t:keys("j e c T W O esc")
	t:wait(500)
	assert(next(signs()) == nil)
end)

test("space G b says who last changed the line", function(t)
	local dir = t:repo("git", { ["a.txt"] = "one\ntwo\n" })
	greed.open(dir .. "/a.txt")
	t:keys("j space G b")
	local messages = t:messages()
	assert(string.find(messages[#messages], "(t ", 1, true), messages[#messages])
end)

-- The view now showing a single file's diff.
local function diff_view(): greed.View
	for _, buffer in greed.buffers() do
		if buffer:kind() == "git-diff" then
			for _, view in buffer:views() do
				return view
			end
		end
	end
	error("no diff view is open")
end

-- The items in the open picker, without the query line.
local function picker_items(): { string }
	local lines = string.split(greed.view():buffer():text(), "\n")
	local out = {}
	for i = 2, #lines do
		if lines[i] ~= "" then
			table.insert(out, string.sub(lines[i], 2))
		end
	end
	return out
end

test(
	"space G s lists the changed files git tracks; picking one opens it at its first change",
	function(t)
		local dir = t:repo("git", {
			["a.txt"] = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n",
			["b.txt"] = "keep\n",
		})
		greed.project.open(dir)
		greed.fs.write(dir .. "/a.txt", "one\nTWO\nthree\nfour\nfive\nseven\n")
		greed.fs.write(dir .. "/c.txt", "brand new\n")
		t:buffer("|x")
		t:run("git-changes")
		-- Only the tracked file with unstaged changes is listed, not the
		-- untracked one.
		local listed = picker_items()
		assert(
			table.concat(listed, " ") == "a.txt",
			"only a.txt is listed: " .. table.concat(listed)
		)

		-- Picking it opens the file itself, at its first change: lines changed
		-- get their sign and a tint across them, and the line removed keeps
		-- its sign on the line it was removed from.
		t:keys("enter")
		local view = greed.view()
		assert(view:buffer():path() == dir .. "/a.txt", "the file itself is open")
		t:expect("one\n|TWO\nthree\nfour\nfive\nseven\n")
		local marks = view:buffer():decorations("git")
		local lines = {}
		for _, mark in marks do
			if mark.line then
				table.insert(lines, view:buffer():line_of(mark.from))
			end
		end
		table.sort(lines)
		assert(table.concat(lines, ",") == "1", "the changed line is tinted")
		local removed = {}
		for _, mark in marks do
			if mark.lines then
				for _, line in mark.lines do
					table.insert(removed, line)
				end
			end
		end
		assert(
			next(removed) == nil,
			"nothing is shown under where a line was: " .. table.concat(removed, ",")
		)
		local opens = false
		for _, mark in marks do
			if mark.sign then
				opens = mark.action ~= nil
			end
		end
		assert(opens, "the sign opens the file's diff")

		-- space G r puts the change under the cursor back, and the marks follow.
		t:keys("space G r")
		assert(view:buffer():text() == "one\ntwo\nthree\nfour\nfive\nseven\n", view:buffer():text())
	end
)

test("space G u lists the untracked files, one by one, and picking one opens it", function(t)
	local dir = t:repo("git", {
		["a.txt"] = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n",
		["b.txt"] = "keep\n",
	})
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "one\nTWO\nthree\nfour\nfive\nseven\n")
	greed.fs.write(dir .. "/c.txt", "brand new\n")
	t:buffer("|x")
	t:run("git-untracked")
	local listed = picker_items()
	-- Only the untracked file, not the tracked one with its changes.
	assert(
		table.concat(listed, " ") == "c.txt",
		"only the untracked file: " .. table.concat(listed, " ")
	)
	t:keys("enter")
	assert(greed.view():buffer():path() == dir .. "/c.txt", "the file is open")
	assert(greed.view():buffer():text() == "brand new\n")
end)

test("a file that isn't text opens like any file; its neighbours do too", function(t)
	local dir = t:repo("git", { ["a.txt"] = "one\n", ["icon.bin"] = "\x89PNG\r\n\x1a\n\0\0" })
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "ONE\n")
	greed.fs.write(dir .. "/icon.bin", "\x89PNG\r\n\x1a\n\1\1")
	t:buffer("|x")
	t:run("git-changes")
	-- icon.bin is listed like any changed file, and opens like one.
	t:keys("down enter")
	assert(#greed.errors() == 0, greed.errors()[1] and greed.errors()[1].message)
	t:run("git-changes")
	t:keys("a . t x t enter")
	assert(greed.view():buffer():text() == "ONE\n", "the text file opens")
end)

test("with nothing changed or untracked, each says so", function(t)
	local dir = t:repo("git", { ["a.txt"] = "one\n" })
	greed.project.open(dir)
	t:buffer("|x")
	t:run("git-changes")
	t:run("git-untracked")
	local messages = t:messages()
	assert(messages[#messages - 1] == "nothing to stage", messages[#messages - 1])
	assert(messages[#messages] == "no untracked files", messages[#messages])
end)

test("every untracked file in nested folders is listed, one by one", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\n" })
	greed.fs.write(dir .. "/a.txt", "A\n")
	-- Nested folders, so a listing that collapses each into one row would
	-- be shorter than the files in it.
	local files = {}
	for _, folder in { "src", "src/deep", "docs" } do
		for i = 1, 12 do
			local path = `{folder}/f{i}.txt`
			table.insert(files, path)
			greed.fs.write(`{dir}/{path}`, `file {i}\n`)
		end
	end
	for i = 1, 12 do
		table.insert(files, `root{i}.txt`)
		greed.fs.write(`{dir}/root{i}.txt`, `file {i}\n`)
	end
	table.sort(files)
	greed.project.open(dir)
	t:buffer("|x")
	t:run("git-untracked")
	local listed = picker_items()
	table.sort(listed)
	assert(
		table.concat(listed, " ") == table.concat(files, " "),
		"every file on its own: " .. table.concat(listed, " ")
	)
end)

test("space G c commits just the latest operation's files, named after it", function(t)
	local dir, git_run = t:repo("git", { ["a.txt"] = "a\n", ["b.txt"] = "b\n" })
	greed.fs.write(dir .. "/b.txt", "mine\n")
	local a = greed.load(dir .. "/a.txt")
	t:buffer("|x")
	operations.run("change a", function()
		a:edit(function(e)
			e:insert(0, "A")
		end)
	end)
	t:keys("space G c")
	local messages = t:messages()
	assert(messages[#messages] == 'committed "change a"', messages[#messages])
	local log = git_run("log", "-1", "--format=%s", "--name-only")
	assert(log == "change a\n\na.txt\n", log)
	local status = git_run("status", "--porcelain")
	assert(status == " M b.txt\n", "b's change stays: " .. status)
end)

test("m i G selects the change under the cursor, m a G its lines", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\nc\n" })
	greed.open(dir .. "/a.txt")
	t:keys("j c B esc")
	t:wait(500)
	t:keys("m a G")
	t:expect("a\n^B\n|c\n")
end)

test("changed_files lists the files changed since the last commit", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\n", ["b.txt"] = "b\n" })
	greed.fs.write(dir .. "/b.txt", "B\n")
	local files = require("@git").changed_files(dir) :: { string }
	assert(#files == 1 and string.match(files[1], "/b%.txt$"), table.concat(files, ", "))
end)

-- What git has staged, as a diff.
local function staged_diff(dir: string): string
	local done = greed.process.run({ "git", "diff", "--cached" }, { cwd = dir })
	return if done then done.stdout else ""
end

test("space G a stages just the change under the cursor, and its sign goes", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\nc\nd\ne\n" })
	greed.open(dir .. "/a.txt")
	t:keys("c A esc g g 4 j c E esc")
	t:wait(500)
	t:keys("g g space G a")
	local staged = staged_diff(dir)
	assert(string.find(staged, "+A", 1, true), staged)
	assert(not string.find(staged, "+E", 1, true), "only that change: " .. staged)
	t:wait(500)
	local s = signs()
	assert(s[0] == nil and s[4] == "~", "signs count from what's staged")
	assert(greed.view():buffer():text() == "A\nb\nc\nd\nE\n", "the file is untouched")
end)

test("space G a in a file's changes stages a hunk; what's left stays marked", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\nc\nd\ne\nf\ng\nh\n", ["b.txt"] = "x\n" })
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "A\nb\nc\nd\ne\nf\ng\nH\n")
	t:buffer("|x")
	t:run("git-changes")
	t:keys("a . t x t enter")
	-- The file is open with both changes marked, at the first.
	local buffer = greed.view():buffer()
	assert(buffer:path() == dir .. "/a.txt")
	t:expect("|A\nb\nc\nd\ne\nf\ng\nH\n")
	t:keys("g g 7 j space G a")
	local staged = staged_diff(dir)
	local messages = t:messages()
	assert(
		string.find(staged, "+H", 1, true) and not string.find(staged, "+A", 1, true),
		staged .. " | " .. table.concat(messages, " | ")
	)
	-- What's left stays marked in place, right away.
	t:wait(500)
	assert(signs()[0] == "~", "the change left keeps its sign")
	assert(greed.view():buffer():text() == "A\nb\nc\nd\ne\nf\ng\nH\n", "the file is untouched")
end)

-- Where the hunk covering `line` starts in a diff's text, counting lines
-- from 0; nil when none does.
local function diff_hunk(text: string, line: number): number?
	local at = 0
	for row in string.gmatch(text .. "\n", "([^\n]*)\n") do
		local first, shown = string.match(row, "^@@ %-%d+,?%d* %+(%d+),?(%d*)")
		if first then
			local covers = if shown == "" then 1 else tonumber(shown :: string) or 0
			if
				line + 1 >= (tonumber(first) :: number)
				and line + 1 < (tonumber(first) :: number) + math.max(covers, 1)
			then
				return at
			end
		end
		at += 1
	end
	return nil
end

test("clicking a sign or git-diff-file shows the file's diff in the panel", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\nc\nd\ne\nf\ng\nc\nd\ne\n" })
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "A\nb\nc\nd\ne\nf\ng\nE\n")
	greed.open(dir .. "/a.txt")
	t:wait(500)
	-- The first change's sign is a button: clicking it opens the diff, as
	-- pressing enter on it does through the command the mark carries.
	local rows = t:draw(40, 12)
	assert(string.find(rows[1] :: string, "~ 1 A", 1, true) == 1, rows[1])
	t:mouse("press", 0, 0)
	t:mouse("release", 0, 0)
	local view = diff_view()
	local text = view:buffer():text()
	assert(string.find(text, "+A", 1, true) and string.find(text, "+E", 1, true), text)
	assert(view:is_pane() == false, "the diff is in the panel")
	-- From the change on line 7 (0-based), the same command lands on its
	-- hunk rather than the first.
	local at = diff_hunk(text, 7)
	assert(at ~= nil, "a hunk covers line 7: " .. text)

	-- The panel follows the file as it's typed in, before anything is
	-- saved: a change typed at the file's end shows in the diff within a
	-- moment.
	local file = greed.load(dir .. "/a.txt")
	local pane = file:views()[1]
	pane:focus()
	pane:set_cursor(file:len())
	t:keys("o t y p e d esc")
	t:wait(500)
	local followed: string = ""
	for _, buffer in greed.buffers() do
		if buffer:kind() == "git-diff" then
			followed = buffer:text()
		end
	end
	assert(string.find(followed, "+typed", 1, true), "the panel followed typing: " .. followed)
	assert(string.find(followed, "+E", 1, true), "the change clicked stays: " .. followed)

	-- git-diff-file from the change on line 7 (0-based) lands on its hunk
	-- rather than the first.
	greed.run("multibuffer-close")
	t:run("git-diff-file", { "a.txt", "7" })
	assert(greed.view():buffer():kind() == "git-diff")
	local pos = greed.view():cursor()
	local shown = greed.view():buffer():text()
	local again = diff_hunk(shown, 8)
	assert(again ~= nil, "a hunk covers line 8: " .. shown)
	assert(
		greed.view():buffer():line_of(pos) <= again :: number,
		"the view is scrolled to the hunk"
	)

	-- Putting a changed line back the way it was takes it out of the
	-- panel, leaving the changes that are left.
	file:edit(function(e)
		e:replace(0, file:len(), "a\nb\nc\nd\ne\nf\ng\nE\ntyped\n")
	end)
	t:wait(500)
	local undone: string = ""
	for _, buffer in greed.buffers() do
		if buffer:kind() == "git-diff" then
			undone = buffer:text()
		end
	end
	assert(not string.find(undone, "+A", 1, true), "the line put back shows nowhere: " .. undone)
	assert(
		string.find(undone, "+E", 1, true) and string.find(undone, "+typed", 1, true),
		"the changes left show: " .. undone
	)
	-- Reverting everything, the panel says so.
	file:edit(function(e)
		e:replace(0, file:len(), "a\nb\nc\nd\ne\nf\ng\nc\nd\ne\n")
	end)
	t:wait(500)
	local reverted: string = ""
	for _, buffer in greed.buffers() do
		if buffer:kind() == "git-diff" then
			reverted = buffer:text()
		end
	end
	assert(reverted == "nothing changed\n", "the panel says so: " .. reverted)
end)

test("space G d shows the file's diff in the panel, on the change under the cursor", function(t)
	local dir = t:repo("git", { ["a.txt"] = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n" })
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "one\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\ntwelve\n")
	greed.open(dir .. "/a.txt")
	t:wait(500)
	local file = greed.load(dir .. "/a.txt")
	local pane = file:views()[1]
	pane:focus()
	pane:set_cursor(file:line_start(11))
	t:keys("space G d")
	local view = diff_view()
	assert(view:is_pane() == false, "the diff is in the panel")
	local shown = view:buffer():text()
	local at = diff_hunk(shown, 11)
	assert(at ~= nil, "a hunk covers line 11: " .. shown)
	assert(view:buffer():line_of(view:cursor()) <= at :: number, "the view is on that hunk")
	-- The change is a hunk of its own, and from the first change the
	-- binding lands on that other hunk instead.
	assert(at :: number > 0, "the changes are hunks of their own: " .. shown)
	greed.run("multibuffer-close")
	pane:focus()
	pane:set_cursor(file:line_start(0))
	t:keys("space G d")
	local first = diff_hunk(diff_view():buffer():text(), 0)
	assert(first ~= nil and first < at, "the top change's hunk comes first")
end)

test("a panel keeps showing the file it was opened on, not one diffed before it", function(t)
	local dir = t:repo("git", { ["a.txt"] = "a\nb\n", ["b.txt"] = "x\ny\n" })
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "A\nb\n")
	greed.fs.write(dir .. "/b.txt", "X\ny\n")
	t:run("git-diff-file", { "a.txt", "0" })
	t:run("git-diff-file", { "b.txt", "0" })
	assert((diff_view():buffer():name() or ""):find("b.txt", 1, true), diff_view():buffer():name())
	-- Typing in a.txt, whose panel was replaced, leaves the panel on b.txt.
	greed.open(dir .. "/a.txt")
	local file = greed.load(dir .. "/a.txt")
	local pane = file:views()[1]
	pane:focus()
	pane:set_cursor(file:len())
	t:keys("o m o r e esc")
	t:wait(500)
	local shown = diff_view():buffer():text()
	assert(shown:find("X", 1, true) and not shown:find("more", 1, true), shown)
	assert((diff_view():buffer():name() or ""):find("b.txt", 1, true), diff_view():buffer():name())
	-- The word the cursor is on at the top of the panel stays under it
	-- across the background poll: with nothing changed, the panel isn't
	-- rewritten, since a rewrite sends the cursor to the diff's end.
	greed.open(dir .. "/b.txt")
	local panel = diff_view()
	local text = panel:buffer():text()
	panel:focus()
	panel:set_cursor(panel:buffer():line_start(0) + 1)
	t:wait(6500)
	assert(panel:buffer():text() == text, "nothing was rewritten")
	assert(
		panel:buffer():line_of(panel:cursor()) == 0,
		"the cursor stays where it is: " .. panel:buffer():line_of(panel:cursor())
	)
end)

test("space G S shows what's staged; u unstages a hunk and c commits", function(t)
	local dir, git_run = t:repo("git", { ["a.txt"] = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\n" })
	greed.project.open(dir)
	greed.fs.write(dir .. "/a.txt", "A\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nL\n")
	git_run("add", "a.txt")
	t:buffer("|x")
	t:keys("space G S")
	local view = greed.view()
	assert(view:buffer():kind() == "git-staged-diff", view:buffer():kind())
	local text = view:buffer():text()
	assert(string.find(text, "+A", 1, true) and string.find(text, "+L", 1, true), text)
	local at = (string.find(text, "+A", 1, true) :: number) - 1
	view:set_selection({ ranges = { { anchor = at, head = at } }, primary = 1 })
	t:keys("u")
	local staged = staged_diff(dir)
	assert(not string.find(staged, "+A", 1, true) and string.find(staged, "+L", 1, true), staged)
	assert(not string.find(view:buffer():text(), "+A", 1, true), "the view follows")
	t:keys("c o n l y space l enter")
	local log = git_run("log", "-1", "--format=%s")
	assert(log == "only l\n", log)
	local after = view:buffer():text()
	assert(string.find(after, "nothing staged", 1, true), after)
end)

test("space G w shows the commits that made the selected lines", function(t)
	local dir, git_run = t:repo("git", { ["a.txt"] = "one\ntwo\nthree\nfour\n" })
	greed.fs.write(dir .. "/a.txt", "one\nTWO\nthree\n")
	git_run("commit", "-q", "-am", "shout two")
	greed.open(dir .. "/a.txt")
	t:keys("j space G w")
	local text = greed.view():buffer():text()
	assert(string.find(text, "^Why line 2 of a.txt are as they are"), text)
	assert(string.find(text, "shout two", 1, true) and string.find(text, "first", 1, true), text)
	assert(string.find(text, "+TWO", 1, true), text)
	-- Agents get the same.
	local why = git.why
	local same = why.history(dir .. "/a.txt", 2, 2) :: string
	assert(string.find(same, "shout two", 1, true), same)
end)

test("the status line shows the branch and the lines changed in the file", function(t)
	local dir, git_run = t:repo("git", { ["a.txt"] = "one\ntwo\nthree\nfour\n" })
	git_run("checkout", "-q", "-b", "topic")
	greed.open(dir .. "/a.txt")
	t:wait(300)
	local _, right = t:status()
	assert(right and string.find(right, " topic ", 1, true), right)
	-- "one" changes, "three" goes, and a line is added at the end.
	t:keys("e c O N E esc j j x d g e o n e w esc")
	t:wait(500)
	_, right = t:status()
	assert(right and string.find(right, " topic +1 ~1 -1 ", 1, true), right)
end)

test("diff on a file shows what changed in it since the last commit", function(t)
	local dir = t:repo("git", { ["a.txt"] = "one\n", ["b.txt"] = "same\n" })
	greed.fs.write(dir .. "/a.txt", "two\n")
	local function diff(path: string)
		for _, action in require("@core").actions.for_kind("file") do
			if action.name == "diff" then
				action.run({ kind = "file", label = path, value = path })
			end
		end
	end
	t:buffer("|x")
	diff(dir .. "/a.txt")
	local text = greed.view():buffer():text()
	assert(string.find(text, "-one", 1, true) and string.find(text, "+two", 1, true), text)
	assert(not string.find(text, "b.txt", 1, true), "only that file")
	diff(dir .. "/b.txt")
	local said = table.concat(t:messages(), "|")
	assert(string.find(said, "hasn't changed", 1, true), said)
end)

test("commit and describe commit what's staged", function(t)
	local dir, git_run = t:repo("git", { ["a.txt"] = "a\n" })
	greed.fs.write(dir .. "/a.txt", "A\n")
	t:buffer("|x")
	git_run("add", "a.txt")
	assert(git.describe(dir, "first change"))
	assert(git_run("log", "-1", "--format=%s") == "first change\n")
	greed.fs.write(dir .. "/a.txt", "A\nB\n")
	git_run("add", "a.txt")
	assert(git.commit({ dir .. "/a.txt" }, "second change"))
	assert(git_run("log", "-1", "--format=%s") == "second change\n")
end)

test("diff gives the changes in progress, staged ones first", function(t)
	local dir, git_run = t:repo("git", { ["a.txt"] = "a\n" })
	assert(select(2, git.diff(dir)) == "git")
	greed.fs.write(dir .. "/a.txt", "A\n")
	git_run("add", dir .. "/a.txt")
	greed.fs.write(dir .. "/a.txt", "A\nB\n")
	local text = select(1, git.diff(dir)) :: string
	assert(string.find(text, "%+A", 1), "staged: " .. text)
	assert(not string.find(text, "%+B", 1), "unstaged: " .. text)
end)
