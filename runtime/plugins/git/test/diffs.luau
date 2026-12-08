local greed = require("@greed")
local test = require("@greed/test")

test("a diff of whole lines matches git's, headers and all", function(t)
	-- The hunks git shows for the two texts, without the file naming
	-- before them or the section it names after the @@ (ours shows none).
	local function git_hunks(old: string, new: string): string
		local dir = t:tempdir({})
		greed.fs.write(dir .. "/old", old)
		greed.fs.write(dir .. "/new", new)
		local done = greed.process.run(
			{ "git", "diff", "--no-index", "-U3", dir .. "/old", dir .. "/new" },
			{ cwd = dir }
		)
		if done == nil or (done.code or 1) > 1 then
			return ""
		end
		local at = string.find(done.stdout, "@@", 1, true)
		local hunks = if at then string.sub(done.stdout, at) else ""
		return (string.gsub(hunks, "@@ ([^@\n]*)@@[^\n]*", "@@ %1@@"))
	end

	local cases = {
		{ "a\nb\nc\nd\ne\nf\ng\nc\nd\ne\n", "A\nb\nc\nd\ne\nf\ng\nE\n" },
		{ "", "x\ny\nz\n" },
		{ "x\ny\nz\n", "" },
		{ "one\n", "one\n" },
		{ "unknown", "nope" },
		{ "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\n", "a\nB\nc\nd\ne\nf\ng\nh\ni\nj\nk\nL\n" },
		{ "hello\nworld\n", "hello\nworld\nagain\n" },
		{ "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n", "1\n2\n3\nX\n5\n6\n7\n8\n9\n10\n" },
		{ "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n", "1\n2\n3\n4\n5\n6\n7\n8\n9\n" },
		{ "same\nsame\nsame\n", "same\nsame\nsame\n" },
		{ "middle\n", "start\nmiddle\nend\n" },
		{
			(function()
				local out = {}
				for i = 1, 300 do
					table.insert(out, `line {i}\n`)
				end
				return table.concat(out, "")
			end)(),
			(function()
				local out = {}
				for i = 1, 300 do
					table.insert(out, if i == 201 then "different\n" else `line {i}\n`)
				end
				return table.concat(out, "")
			end)(),
		},
	}
	local bad = 0
	for i, case in cases do
		local mine = greed.unified(case[1], case[2])
		local theirs = git_hunks(case[1], case[2])
		if mine ~= theirs then
			bad += 1
			print(`case {i}`)
			print("mine: [" .. mine .. "]")
			print("git:  [" .. theirs .. "]")
		end
	end
	assert(bad == 0, `{bad} of {#cases} differ from git`)
end)
