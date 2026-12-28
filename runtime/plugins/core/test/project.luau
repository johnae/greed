local test = require("@greed/test")
local greed = require("@greed")
local project = require("@core").project

test("a project's root is the nearest folder up with a marker in it", function(t)
	local dir = t:tempdir({
		[".git/HEAD"] = "",
		["src/deep/main.rs"] = "",
		["sub/.jj/x"] = "",
		["sub/a.txt"] = "",
	})
	assert(
		project.root(dir .. "/src/deep/main.rs") == dir,
		project.root(dir .. "/src/deep/main.rs")
	)
	assert(project.root(dir .. "/src/deep") == dir)
	assert(project.root(dir .. "/sub/a.txt") == dir .. "/sub", "the nearest marker wins")
end)

test("without a marker, the root is the starting directory", function(t)
	local dir = t:tempdir({ ["a.txt"] = "" })
	-- The temporary directory might be inside a project; only check when not.
	local root = project.root(dir .. "/a.txt")
	assert(root == greed.fs.cwd() or string.sub(dir, 1, #root) == root, root)
end)

test("paths resolve from the shown project's root, wherever Greed started", function(t)
	local dir = t:tempdir({ [".git/HEAD"] = "", ["src/a.rs"] = "" })
	t:run("project", { dir })
	assert(greed.fs.cwd() ~= dir, "the project isn't where Greed started")
	local a = dir .. "/src/a.rs"
	assert(project.resolve("src/a.rs") == a, project.resolve("src/a.rs"))
	assert(project.resolve("./src/../src//a.rs") == a, "cleaned")
	assert(project.resolve(a) == a, "a full path stays")
	assert(project.resolve("/x/./y/../z") == "/x/z")
	assert(project.resolve("a.rs", "/elsewhere") == "/elsewhere/a.rs", "from another root")
	local home = assert(greed.fs.dirs().home)
	assert(project.resolve("~/notes.md") == home .. "/notes.md")
	assert(project.resolve("~") == home)
end)

test("paths show relative to the project, and from ~ outside it", function(t)
	local dir = t:tempdir({ [".git/HEAD"] = "" })
	t:run("project", { dir })
	assert(project.relative(dir .. "/src/a.rs") == "src/a.rs")
	assert(project.relative("src/a.rs") == "src/a.rs", "relative paths are from the root")
	assert(project.relative(dir) == ".")
	assert(project.relative(dir .. "-old/a.rs") == dir .. "-old/a.rs", "a longer name is outside")
	assert(project.relative("/p/a.rs", "/p") == "a.rs")
	assert(project.relative("/p/a.rs", "/") == "p/a.rs")
	local home = assert(greed.fs.dirs().home)
	assert(project.tilde(home .. "/src") == "~/src")
	assert(project.tilde(home) == "~")
	assert(project.tilde(home .. "x/src") == home .. "x/src")
	assert(project.short(dir .. "/a.rs") == "a.rs")
	assert(project.short(home .. "/elsewhere/a.rs", "/p") == "~/elsewhere/a.rs")
	assert(project.short("/etc/hosts", "/p") == "/etc/hosts")
end)

test(":project opens a project, or switches to it when it's open", function(t)
	local a = t:tempdir({ [".git/HEAD"] = "", ["x.txt"] = "" })
	local b = t:tempdir({ [".jj/repo"] = "" })
	t:run("project", { a .. "/x.txt" })
	assert(greed.project.current().root == a, greed.project.current().root)
	t:run("project", { b })
	assert(greed.project.current().root == b)
	local count = #greed.project.list()
	t:run("project", { a })
	assert(greed.project.current().root == a and #greed.project.list() == count, "switched back")
end)

test(":project takes ~ and paths from the project, and opens a file it names", function(t)
	local home = assert(greed.fs.dirs().home)
	local dir = t:tempdir({ ["infra/.git/HEAD"] = "", ["infra/README.md"] = "# Infra\n" })
	-- A path under the home folder, written from ~ as you'd type it.
	local tilde = project.tilde(`{dir}/infra/README.md`)
	t:run("project", { tilde })
	assert(greed.project.current().root == `{dir}/infra`, greed.project.current().root)
	assert(greed.view():buffer():path() == `{dir}/infra/README.md`, "the file opened")
	assert(string.sub(tilde, 1, 1) == "~" or not string.find(dir, home, 1, true), tilde)
end)

test("a folder without a marker is its own project", function(t)
	local dir = t:tempdir({ ["notes.md"] = "" })
	t:run("project", { dir })
	-- Unless the temporary folder is inside a project of its own.
	local root = greed.project.current().root
	assert(root == dir or string.sub(dir, 1, #root) == root, root)
end)

test("closing a project refuses unsaved changes unless forced", function(t)
	local dir = t:tempdir({ [".git/HEAD"] = "", ["a.txt"] = "a" })
	t:run("project", { dir })
	greed.open(dir .. "/a.txt")
	t:keys("i x esc")
	local ok = pcall(function()
		t:run("project-close")
	end)
	assert(not ok, "refused")
	greed.run("project-close", { force = true })
	assert(greed.project.current().root ~= dir)
end)

test(":q closes the project and lets go when others are open, and quits on the last", function(t)
	local dir = t:tempdir({ [".git/HEAD"] = "" })
	t:run("project", { dir })
	assert(#greed.project.list() == 2)
	t:run("quit")
	assert(#greed.project.list() == 1 and not t:quitting(), "one project left, still running")
	t:run("quit")
	assert(t:quitting(), "the last one quits")
end)

test(":session sends the client to a project's session, and needs somewhere to go", function(t)
	t:buffer("|x")
	assert(not pcall(function()
		t:run("session")
	end), "needs a name or a path")
	local dir = t:tempdir({ [".git/HEAD"] = "" })
	t:run("session", { dir })
	local to = t:switched()
	assert(to and to.path == dir and to.session == nil, "to the project's session")
	assert(t:switched() == nil, "asked once")
	assert(not pcall(greed.session.switch, {} :: any), "switch needs a name or a path")
end)

test("space B and :session-home send the client back and home, home maybe to a session", function(t)
	t:buffer("|x")
	t:keys("space B")
	local to = t:switched()
	assert(to and to.back and not to.home and to.session == nil and to.host == nil, "back")
	t:run("session-home")
	to = t:switched()
	assert(to and to.home and not to.back, "home")
	local mixes: { any } = {
		{ back = true, home = true },
		{ back = true, name = "x" },
		{ home = true, window = true },
		{ home = true, host = "eris" },
	}
	for _, mixed in mixes do
		assert(not pcall(greed.session.switch, mixed :: any), "back and home go alone")
	end
	-- Home may name a session on the client's machine.
	greed.session.switch({ home = true, name = "notes" })
	to = t:switched()
	assert(to and to.home and to.session == "notes", "home to a session")
end)

test(":project needs a path, and the only project can't be closed", function(t)
	t:buffer("|x")
	assert(not pcall(function()
		t:run("project")
	end))
	while #greed.project.list() > 1 do
		greed.project.close(greed.project.current().id)
	end
	local ok, err = pcall(function()
		t:run("project-close")
	end)
	assert(not ok and string.find(tostring(err), "only project", 1, true), tostring(err))
end)

test("a project's own config runs once you trust it, and from then on", function(t)
	greed.option.set("project-trust", "ask")
	local core = require("@core")
	local dir = t:tempdir({
		[".git/HEAD"] = "",
		[".greed/init.luau"] = "require('@greed').option.set('indent', 'PROJECT')\n",
	})
	t:buffer("|x")
	greed.run("project", { args = { dir } })
	assert(greed.option.get("indent") ~= "PROJECT", "not before it's trusted")
	local messages = t:messages()
	assert(string.find(messages[#messages], ":trust", 1, true), messages[#messages])
	t:run("trust")
	assert(greed.option.get("indent") == "PROJECT", "trusting runs it")
	assert(table.find(core.project.trusted(), dir), "and remembers")
	greed.option.set("indent", "    ")
	greed.project.close(greed.project.current().id)
	greed.run("project", { args = { dir } })
	assert(
		greed.option.get("indent") == "PROJECT",
		"trusted projects run their config when they open"
	)
end)

test("a project without its own config can be trusted to run its code", function(t)
	greed.option.set("project-trust", "ask")
	local dir = t:tempdir({ [".git/HEAD"] = "", ["a.txt"] = "" })
	t:buffer("|x")
	greed.run("project", { args = { dir } })
	assert(not project.trusts(`{dir}/a.txt`), "not before")
	t:run("trust")
	assert(project.trusts(`{dir}/a.txt`), "its files are trusted")
	assert(not project.trusts(`{dir}-other/a.txt`), "a folder named like it isn't")
	greed.option.set("project-trust", "off")
	assert(project.trusts("/anywhere/else"), "off trusts every project")
end)

test("a path is inside a folder only once its .. and . are worked out", function()
	assert(project.clean("/a/b/../c/./d//e") == "/a/c/d/e", project.clean("/a/b/../c/./d//e"))
	assert(project.clean("/../x") == "/x")
	assert(project.inside("/p/notes/a.md", "/p/notes"))
	assert(project.inside("/p/notes", "/p/notes/"), "the folder itself")
	assert(not project.inside("/p/notes/../CLAUDE.md", "/p/notes"), "climbs out")
	assert(not project.inside("/p/notes-old/a.md", "/p/notes"), "a folder with a longer name")
	assert(project.inside("/p/notes/x/../a.md", "/p/notes"), "climbs out and back in")
end)

test("a link in a folder that leads out of it isn't really inside", function(t)
	local dir = t:tempdir({ ["p/a.md"] = "a", ["out/b.md"] = "b" })
	local function link(to: string, at: string)
		local ran = assert(greed.process.run({ "ln", "-s", to, `{dir}/p/{at}` }))
		assert(ran.code == 0, ran.stderr)
	end
	link("../out", "away")
	link("../out/new.md", "dangling.md")
	link("a.md", "here.md")
	link("round.md", "round.md")
	link("longer/x", "longer")
	link("missing/../../out/new.md", "climbs.md")
	local function inside(path: string): boolean
		return project.really_inside(`{dir}/p/{path}`, `{dir}/p`)
	end
	assert(inside("a.md") and inside("here.md") and inside("sub/new.md"))
	for _, path in
		{
			"away/b.md",
			"away/new.md",
			"away/missing/../new.md",
			"dangling.md",
			"climbs.md",
			"../out/b.md",
		}
	do
		assert(not inside(path), path)
	end
	assert(inside("round.md") and inside("longer/y"), "they lead nowhere")
	assert(project.really_inside(`{dir}/p/away/b.md`, `{dir}/p/away`), "the folder's a link itself")
end)

test("a path's basename is its last part, trailing slashes or not", function()
	assert(project.basename("src/main.rs") == "main.rs")
	assert(project.basename("/home/me/src/") == "src")
	assert(project.basename("main.rs") == "main.rs")
	assert(project.basename("/") == nil)
	assert(project.basename("") == nil)
end)

test("window-new needs a window, and in a terminal says so", function(t)
	t:buffer("|x")
	t:run("window-new")
	assert(t:switched() == nil, "nowhere to go")
	local messages = t:messages()
	assert(string.find(messages[#messages], "from a window", 1, true), messages[#messages])
end)

-- The question about trusting a project, while it's shown: its text.
local function trust_question(): string?
	for _, buffer in greed.buffers() do
		if buffer:kind() == "trust" then
			return buffer:text()
		end
	end
	return nil
end

test(
	"a file opening in a project you haven't trusted asks before its language server runs",
	function(t)
		greed.option.set("project-trust", "ask")
		greed.lsp.server({ language = "trustlang", command = { "sh" } })
		greed.filetype("trustlang", { extensions = { "tl" } })
		local dir = t:tempdir({ [".git/HEAD"] = "", ["a.tl"] = "x\n" })
		t:buffer("|x")
		greed.open(`{dir}/a.tl`)
		t:wait_for(function()
			return trust_question() ~= nil
		end)
		assert(string.find(assert(trust_question()), project.tilde(dir), 1, true) ~= nil)
		-- It stays until it's answered: other keys do nothing meanwhile.
		t:keys("i")
		assert(trust_question() ~= nil, "still asking")
		assert(not string.find(greed.mode.get(), "insert", 1, true), greed.mode.get())
		t:keys("n")
		assert(trust_question() == nil, "answered")
		assert(not project.trusts(`{dir}/a.tl`), "not now")
		-- y trusts it.
		local other = t:tempdir({ [".git/HEAD"] = "", ["b.tl"] = "x\n" })
		greed.open(`{other}/b.tl`)
		t:wait_for(function()
			return trust_question() ~= nil
		end)
		t:keys("y")
		t:wait_for(function()
			return project.trusts(`{other}/b.tl`)
		end)
		-- A server that isn't installed, or only reads files, asks nothing.
		for _, server in { { "no-such-server-greed" }, { "sh" } } do
			local reads_only = server[1] == "sh"
			greed.lsp.server({ language = "trustlang", command = server, reads_only = reads_only })
			local quiet = t:tempdir({ [".git/HEAD"] = "", ["c.tl"] = "x\n" })
			greed.open(`{quiet}/c.tl`)
			assert(not greed.lsp.waits(greed.view():buffer()), "nothing waits")
			t:wait(100)
			assert(trust_question() == nil, "nothing asked")
		end
		greed.lsp.remove("trustlang")
		greed.option.set("project-trust", "off")
	end
)

test("outside a repository, the folder trusted is the one the language server runs in", function(t)
	greed.option.set("project-trust", "ask")
	greed.lsp.server({
		language = "trustlang",
		command = { "sh" },
		root_markers = { "Trust.toml" },
	})
	greed.filetype("trustlang", { extensions = { "tl" } })
	local dir = t:tempdir({ ["Trust.toml"] = "", ["src/a.tl"] = "x\n" })
	t:buffer("|x")
	greed.open(`{dir}/src/a.tl`)
	t:wait_for(function()
		return trust_question() ~= nil
	end)
	local asked = assert(trust_question())
	assert(not string.find(asked, "/src", 1, true), asked)
	t:keys("y")
	t:wait_for(function()
		return project.trusts(`{dir}/Trust.toml`)
	end)
	assert(not greed.lsp.waits(greed.view():buffer()), "its server may start")
	greed.lsp.remove("trustlang")
	greed.option.set("project-trust", "off")
end)

test("greed.fs takes a relative path from the shown project's root", function(t)
	local dir = t:tempdir({ [".git/HEAD"] = "", ["notes/a.md"] = "from the project\n" })
	t:run("project", { dir })
	assert(greed.fs.cwd() ~= dir, "not where Greed started")
	local read = greed.fs.read("notes/a.md")
	assert(read == "from the project\n", tostring(read))
	assert(greed.fs.write("notes/b.md", "written\n"))
	assert(greed.fs.read(`{dir}/notes/b.md`) == "written\n", "written there too")
	assert(greed.fs.stat("notes") ~= nil and #(greed.fs.list("notes") or {}) == 2)
end)

test("a y you were typing when a project asks doesn't trust it", function(t)
	greed.option.set("project-trust", "ask")
	-- Long enough that a slow machine still presses y within it.
	greed.option.set("answer-pause", 2000)
	greed.lsp.server({ language = "trustlang", command = { "sh" } })
	greed.filetype("trustlang", { extensions = { "tl" } })
	local dir = t:tempdir({ [".git/HEAD"] = "", ["a.tl"] = "x\n" })
	t:buffer("|x")
	greed.open(`{dir}/a.tl`)
	t:wait_for(function()
		return trust_question() ~= nil
	end)
	t:keys("y")
	t:wait(2100)
	assert(trust_question() ~= nil, "still asking")
	assert(not project.trusts(`{dir}/a.tl`), "too soon")
	t:keys("y")
	t:wait_for(function()
		return project.trusts(`{dir}/a.tl`)
	end)
	greed.lsp.remove("trustlang")
	greed.option.set("project-trust", "off")
end)

test("a folder is added to a project with links followed, and only a sensible one", function(t)
	local dir = t:tempdir({
		["app/.git/HEAD"] = "",
		["app/src/a.txt"] = "",
		["lib/deep/b.txt"] = "",
		["file.txt"] = "",
	})
	t:run("project", { `{dir}/app` })
	local real = greed.fs.real(dir)
	assert(#project.folders() == 0 and #project.roots() == 1)
	local refused = {
		[`{dir}/none`] = "there's no folder",
		[`{dir}/file.txt`] = "there's no folder",
		[`{dir}/app/src`] = "in the project already",
		[dir] = "has the project in it",
		["/"] = "too much to add",
		["~"] = "too much to add",
		[assert(greed.fs.dirs().data)] = "",
	}
	for path, why in refused do
		local added, said = project.add_folder(path)
		assert(added == nil and said and string.find(said, why, 1, true), `{path}: {said}`)
	end
	-- One in it first, which the whole of it takes the place of.
	assert(project.add_folder("../lib/deep") == `{real}/lib/deep`)
	t:run("project-add", { `{dir}/lib` })
	assert(
		table.concat(project.folders(), " ") == `{real}/lib`,
		table.concat(project.folders(), " ")
	)
	assert(project.roots()[1] == `{dir}/app` and project.roots()[2] == `{real}/lib`)
	local _, again = project.add_folder(`{dir}/lib/deep`)
	assert(again and string.find(again, "added already", 1, true), again)
	-- They're this project's alone.
	assert(#project.folders(`{dir}/other`) == 0)
	t:run("project-remove", { "lib" })
	assert(#project.folders() == 0)
	local gone, why = project.remove_folder("lib")
	assert(gone == nil and why == "lib isn't added to this project", why)
end)

test("a list of folders that can't be read isn't written over", function(t)
	local dir = t:tempdir({ ["app/a.txt"] = "", ["lib/b.txt"] = "" })
	t:run("project", { `{dir}/app` })
	local file = `{greed.fs.dirs().data}/project-folders.json`
	local before = greed.fs.read(file)
	greed.fs.write(file, "{ broken")
	assert(#project.folders() == 0)
	local ok, why = pcall(project.add_folder, `{dir}/lib`, nil)
	assert(not ok and string.find(tostring(why), "can't be read", 1, true), tostring(why))
	assert(greed.fs.read(file) == "{ broken")
	greed.fs.write(file, before or "{}")
end)

test("a repository can't add folders to itself", function(t)
	local dir = t:tempdir({ ["lib/b.txt"] = "" })
	local list = greed.json.encode({ [`{dir}/app`] = { `{dir}/lib` } })
	for _, name in { "project-folders.json", ".greed/project-folders.json" } do
		greed.fs.write(`{dir}/app/{name}`, list)
	end
	t:run("project", { `{dir}/app` })
	assert(#project.folders() == 0)
end)

test("a folder that became a link since doesn't count", function(t)
	local dir = t:tempdir({ ["app/a.txt"] = "", ["lib/b.txt"] = "", ["secret/c.txt"] = "" })
	t:run("project", { `{dir}/app` })
	assert(project.add_folder(`{dir}/lib`))
	assert(
		greed.process.run({ "sh", "-c", 'rm -r "$1/lib" && ln -s "$1/secret" "$1/lib"', "sh", dir })
	)
	assert(#project.folders() == 0, table.concat(project.folders(), " "))
end)
