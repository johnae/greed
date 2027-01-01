local test = require("@greed/test")
local greed = require("@greed")
local core = require("@core")

test("quit refuses while there are unsaved changes", function(t)
	t:buffer("|abc")
	t:keys("i x esc")
	local ok, err = pcall(function()
		t:run("quit")
	end)
	assert(not ok, "quit should refuse")
	assert(string.find(tostring(err), "unsaved changes", 1, true), tostring(err))
	assert(not t:quitting(), "still running")

	greed.run("quit", { force = true })
	assert(t:quitting(), "force quits anyway")
end)

test("quit goes ahead when nothing changed", function(t)
	t:buffer("|abc")
	t:run("quit")
	assert(t:quitting(), "quit")
end)

test("open needs a path", function(t)
	t:buffer("|abc")
	local ok, err = pcall(function()
		t:run("open")
	end)
	assert(not ok and string.find(tostring(err), "path", 1, true), tostring(err))
end)

test(":w writes the file, and :w PATH makes PATH the buffer's file", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one" })
	greed.open(dir .. "/a.txt")
	t:keys("g l a ! esc")
	t:run("save")
	assert(greed.fs.read(dir .. "/a.txt") == "one!", (greed.fs.read(dir .. "/a.txt")))
	assert(not greed.view():buffer():modified(), "saved")
	local messages = t:messages()
	assert(string.find(messages[#messages], "wrote", 1, true), messages[#messages])

	t:run("save", { dir .. "/b.txt" })
	assert(greed.fs.read(dir .. "/b.txt") == "one!")
	assert(greed.view():buffer():path() == dir .. "/b.txt", greed.view():buffer():path())
end)

test(":w into a folder that isn't there refuses, and :w! makes it", function(t)
	local dir = t:tempdir()
	greed.open(dir .. "/sub/deeper/a.txt")
	t:keys("i x esc")
	local ok, err = pcall(function()
		t:run("save")
	end)
	assert(not ok and string.find(tostring(err), ":w!", 1, true), tostring(err))
	assert(greed.fs.stat(dir .. "/sub") == nil, "no folder made")
	assert(greed.view():buffer():modified(), "not saved")

	greed.run("save", { force = true })
	assert(greed.fs.read(dir .. "/sub/deeper/a.txt") == "x", "made and saved")

	greed.run("save", { args = { dir .. "/other/b.txt" }, force = true })
	assert(greed.fs.read(dir .. "/other/b.txt") == "x", "with a path too")

	greed.open(dir .. "/more/c.txt")
	t:keys("i c esc")
	ok, err = pcall(function()
		t:run("save-all")
	end)
	assert(not ok and string.find(tostring(err), ":wa!", 1, true), tostring(err))
	greed.run("save-all", { force = true })
	assert(greed.fs.read(dir .. "/more/c.txt") == "c", "save-all forced makes it")
end)

test("ctrl-s saves from any mode", function(t)
	local dir = t:tempdir({ ["a.txt"] = "x" })
	greed.open(dir .. "/a.txt")
	t:keys("i y ctrl-s")
	assert(greed.fs.read(dir .. "/a.txt") == "yx", (greed.fs.read(dir .. "/a.txt")))
end)

test("buffers of a kind with a saver save through it", function(t)
	local saved = nil
	require("@core").file.on_save("notes", function(buffer)
		saved = buffer:text()
	end)
	local buffer = greed.create_buffer("notes", "hello")
	greed.view():show(buffer)
	t:run("save")
	assert(saved == "hello", tostring(saved))
end)

test(":qa refuses with unsaved changes in any file, and force quits anyway", function(t)
	local first = t:tempdir({ [".git/HEAD"] = "", ["a.txt"] = "a" })
	local second = t:tempdir({ [".git/HEAD"] = "", ["b.txt"] = "b" })
	greed.project.set_root(first)
	greed.open(first .. "/a.txt")
	t:keys("i x esc")
	greed.project.set_root(second)
	local ok, err = pcall(function()
		t:run("quit-all")
	end)
	assert(not ok and string.find(tostring(err), "a.txt", 1, true), tostring(err))
	assert(not t:quitting())
	greed.run("quit-all", { force = true })
	assert(t:quitting(), "force quits")
end)

test(":wq saves, then quits", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a" })
	greed.open(dir .. "/a.txt")
	t:keys("i z esc")
	t:run("save-quit")
	assert(greed.fs.read(dir .. "/a.txt") == "za")
	assert(t:quitting())
end)

test(":detach lets the client go and keeps running", function(t)
	t:buffer("|abc")
	t:run("detach")
	assert(t:detached(), "detached")
	assert(not t:quitting(), "still running")
	assert(not t:detached(), "only once")
end)

-- Whether a buffer for `path` is open.
local function is_open(path: string): boolean
	for _, buffer in greed.buffers() do
		if buffer:path() == path then
			return true
		end
	end
	return false
end

test(":bc closes the buffer and shows the file opened before it", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a", ["b.txt"] = "b", ["c.txt"] = "c" })
	greed.open(dir .. "/a.txt")
	greed.open(dir .. "/b.txt")
	greed.open(dir .. "/c.txt")
	t:run("buffer-close")
	assert(not is_open(dir .. "/c.txt"), "c is closed")
	assert(greed.view():buffer():path() == dir .. "/b.txt", greed.view():buffer():path())

	-- With no other file left, an empty buffer takes its place.
	t:run("buffer-close")
	t:run("buffer-close")
	assert(greed.view():buffer():path() == nil and greed.view():buffer():text() == "")
	assert(not is_open(dir .. "/a.txt"))
end)

test(":bc refuses with unsaved changes, and :bc! closes anyway", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a" })
	greed.open(dir .. "/a.txt")
	t:keys("i x esc")
	local ok, err = pcall(function()
		t:run("buffer-close")
	end)
	assert(not ok and string.find(tostring(err), "unsaved changes", 1, true), tostring(err))
	assert(is_open(dir .. "/a.txt"), "still open")
	greed.run("buffer-close", { force = true })
	assert(not is_open(dir .. "/a.txt"), "forced")
	assert(greed.fs.read(dir .. "/a.txt") == "a", "and the file is as it was")
end)

test("a buffer's close action closes it as :bc does, refusing over unsaved changes", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a", ["b.txt"] = "b" })
	greed.open(dir .. "/a.txt")
	greed.open(dir .. "/b.txt")
	local b = assert(core.objects.get(`buffer:{greed.view():buffer():id()}`))
	assert(core.objects.act(b, "close"))
	assert(not is_open(dir .. "/b.txt"), "b is closed")
	assert(greed.view():buffer():path() == dir .. "/a.txt", "a shows in its place")
	t:keys("i x esc")
	local a = assert(core.objects.get(`buffer:{greed.view():buffer():id()}`))
	local ok, err = pcall(core.objects.act, a, "close", nil, nil)
	assert(not ok and string.find(tostring(err), "unsaved changes", 1, true), tostring(err))
	assert(is_open(dir .. "/a.txt"), "still open")
end)

test(":bco closes every other file", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a", ["b.txt"] = "b", ["c.txt"] = "c" })
	greed.open(dir .. "/a.txt")
	greed.open(dir .. "/b.txt")
	greed.open(dir .. "/c.txt")
	t:run("buffer-close-others")
	assert(is_open(dir .. "/c.txt"))
	assert(not is_open(dir .. "/a.txt") and not is_open(dir .. "/b.txt"))
end)

test("a buffer a view shows can't close until something else is shown", function(t)
	t:buffer("|abc")
	local buffer = greed.view():buffer()
	local closed: number? = nil
	greed.on("buffer.closed", function(event)
		closed = event.id
	end)
	assert(not pcall(buffer.close, buffer), "shown")
	local id = buffer:id()
	-- Without a file it would go by itself once nothing shows it.
	buffer:set_kept(true)
	greed.view():show(greed.create_buffer("file", "other"))
	buffer:close()
	assert(closed == id, "plugins hear about it")
end)

test("quit in a panel or a float closes just that", function(t)
	t:buffer("|abc")
	local main = greed.view()
	local panel = greed.panel(greed.create_buffer("notes", "a panel"), { side = "right" })
	panel:focus()
	t:run("quit")
	assert(not t:quitting(), "the editor goes on")
	assert(greed.view():id() == main:id(), "back in the file")
	greed.float(greed.create_buffer("notes", "a float"), {}):focus()
	t:run("quit")
	assert(not t:quitting() and greed.view():id() == main:id(), "the float closed")
end)

test("open and save take ~ as the home folder", function(t)
	t:buffer("|")
	local home = assert(greed.fs.dirs().home)
	greed.fs.write(`{home}/notes.md`, "my notes\n")
	t:run("open", { "~/notes.md" })
	local buffer = greed.view():buffer()
	assert(buffer:path() == `{home}/notes.md`, tostring(buffer:path()))
	assert(buffer:text() == "my notes\n", buffer:text())
	t:run("save", { "~/copy.md" })
	assert(greed.fs.read(`{home}/copy.md`) == "my notes\n", "saved there")
end)

test("greed.fs takes ~ as the home folder everywhere", function()
	local home = assert(greed.fs.dirs().home)
	assert(greed.fs.mkdir("~/made"))
	assert(greed.fs.stat(`{home}/made`), "made in the home folder")
	assert(greed.fs.write("~/made/a.txt", "a\n"))
	assert(greed.fs.read("~/made/a.txt") == "a\n")
	assert(greed.fs.read_bytes("~/made/a.txt") == "a\n")
	assert(greed.fs.read_bytes("~/made/a.txt", 1) == "a", "its first bytes")
	assert(greed.fs.read_bytes("~/made/a.txt", 5, 1) == "\n", "from further in")
	assert(greed.fs.read_bytes("~/made/a.txt", 5, 2) == "", "nothing past its end")
	assert((assert(greed.fs.stat("~/made/a.txt"))).kind == "file")
	assert(assert(greed.fs.list("~/made"))[1].name == "a.txt")
	assert(greed.fs.copy("~/made/a.txt", "~/made/b.txt"))
	assert(greed.fs.rename("~/made/b.txt", "~/made/c.txt"))
	assert(greed.fs.read(`{home}/made/c.txt`) == "a\n")
	assert(greed.fs.remove("~/made/c.txt"))
	assert(greed.fs.stat(`{home}/made/c.txt`) == nil)
	-- Only at the start, as a shell has it.
	assert(greed.fs.stat("~nobody/x") == nil)
end)

test("on-quit keeps the session while something runs, and as told", function()
	local file = require("@core").file
	local running = {}
	file.running("test", function()
		return running
	end)
	assert(not file.keeps(false), "nothing runs: auto ends it")
	assert(file.keeps(true), "over ssh it's kept by default")
	running = { "a build" }
	local keeps, busy = file.keeps(false)
	assert(keeps and busy[1] == "a build", "kept while a build runs")
	greed.option.set("on-quit", "end")
	assert(not file.keeps(false), "end ends it anyway")
	greed.option.set("on-quit-remote", "auto")
	assert(file.keeps(true), "auto over ssh keeps it while a build runs")
	running = {}
	assert(not file.keeps(true), "and ends it once nothing does")
	greed.option.set("on-quit", "keep")
	assert(file.keeps(false), "keep always keeps it")
	greed.option.set("on-quit", "auto")
	greed.option.set("on-quit-remote", "keep")
	file.running("test", function()
		return {}
	end)
end)

test("quit outside a session ends it even with on-quit keep", function(t)
	t:buffer("|abc")
	greed.option.set("on-quit", "keep")
	t:run("quit")
	assert(t:quitting(), "quit")
	greed.option.set("on-quit", "auto")
end)

test("a file's open buffer is found however its path is written", function(t)
	local core = require("@core")
	local dir = t:tempdir({ [".git/HEAD"] = "", ["src/a.rs"] = "a\n" })
	greed.project.set_root(dir)
	local buffer = greed.load(dir .. "/src/a.rs")
	for _, spelling in
		{ "src/a.rs", "./src//a.rs", dir .. "/src/a.rs", dir .. "/src/../src/./a.rs" }
	do
		local found = core.file.buffer(spelling)
		assert(found and found:id() == buffer:id(), spelling)
	end
	local found = greed.buffer_for(dir .. "/x/../src/a.rs")
	assert(found and found:id() == buffer:id(), "greed.buffer_for works out ..")
	assert(core.file.buffer("src/b.rs") == nil, "not open")
	assert(greed.buffer_for(dir .. "/src/b.rs") == nil, "and finding doesn't open it")
	local home = assert(greed.fs.dirs().home)
	local notes = greed.load(home .. "/notes.md")
	local by_home = greed.buffer_for("~/notes.md")
	assert(by_home and by_home:id() == notes:id(), "~ is the home folder")
	local resolved = core.file.buffer("~/notes.md")
	assert(resolved and resolved:id() == notes:id())
end)

test("a file's text is as you have it, unsaved changes included", function(t)
	local core = require("@core")
	local dir = t:tempdir({ [".git/HEAD"] = "", ["a.txt"] = "disk\n", ["b.txt"] = "b\n" })
	greed.project.set_root(dir)
	local buffer = greed.load(dir .. "/a.txt")
	buffer:edit(function(e)
		e:replace(0, 4, "unsaved")
	end)
	assert(core.file.text("a.txt") == "unsaved\n", "the buffer's text")
	assert(core.file.text(dir .. "/b.txt") == "b\n", "a closed file's from disk")
	local text, err = core.file.text("missing.txt")
	assert(text == nil and err, "nil and why for no file")
end)

test("writing a file goes through its buffer when it's open, and to disk when not", function(t)
	local core = require("@core")
	local dir = t:tempdir({ [".git/HEAD"] = "", ["a.txt"] = "one two\n", ["b.txt"] = "b\n" })
	greed.project.set_root(dir)
	greed.open(dir .. "/a.txt")
	local buffer = greed.view():buffer()
	local through = core.file.write("a.txt", "three", { from = 4, to = 7 })
	assert(through and through:id() == buffer:id(), "through the open buffer")
	assert(buffer:text() == "one three\n" and not buffer:modified(), "and saved")
	assert(greed.fs.read(dir .. "/a.txt") == "one three\n")
	greed.view():undo()
	assert(buffer:text() == "one two\n", "undo takes it back")

	assert(core.file.write("b.txt", "B", { from = 0, to = 1 }) == nil, "a closed file")
	assert(greed.fs.read(dir .. "/b.txt") == "B\n")
	assert(greed.buffer_for(dir .. "/b.txt") == nil, "isn't opened")
	local loaded = core.file.write("b.txt", "x\n", { load = true })
	assert(loaded and loaded:text() == "x\n", "unless asked to")
	assert(core.file.write("new/c.txt", "c\n", { load = true }) == nil, "a new file")
	assert(greed.fs.read(dir .. "/new/c.txt") == "c\n")
	assert(not pcall(core.file.write, "/nonexistent-dir/x/y.txt", "x", nil), "fails with why")
end)

-- Registers an opener for .view files that shows a buffer saying what it
-- opened, or fails for files holding "bad".
local function view_opener()
	local file = require("@core").file
	file.opener(function(path)
		return string.match(path, "%.view$") ~= nil
	end, function(path, views)
		if greed.fs.read(path) == "bad" then
			return "can't show " .. path
		end
		local shown = greed.create_buffer("viewer", "viewing " .. path)
		for _, view in views do
			view:show(shown)
		end
		return nil
	end)
end

test("an opener shows its files directly, and takes over ones opened as text", function(t)
	view_opener()
	local dir = t:tempdir({ ["a.view"] = "bytes", ["b.view"] = "bytes" })
	t:buffer("|")
	require("@core").file.open(dir .. "/a.view")
	assert(greed.view():buffer():kind() == "viewer", greed.view():buffer():kind())
	assert(greed.buffer_for(dir .. "/a.view") == nil, "no text buffer for it")
	greed.open(dir .. "/b.view")
	assert(greed.view():buffer():text() == "viewing " .. dir .. "/b.view")
end)

test("a file its opener can't show opens as text, saying why once", function(t)
	view_opener()
	local dir = t:tempdir({ ["c.view"] = "bad" })
	t:buffer("|")
	require("@core").file.open(dir .. "/c.view")
	assert(greed.view():buffer():text() == "bad")
	local said = 0
	for _, message in t:messages() do
		if string.find(message, "can't show", 1, true) then
			said += 1
		end
	end
	assert(said == 1, `said it {said} times`)
end)

test("open_at puts the cursor on a line and column, kept inside the file", function(t)
	local dir = t:tempdir({ ["a.txt"] = "one\ntwo\nthree" })
	local file = require("@core").file
	file.open_at(dir .. "/a.txt", 1, 2)
	t:expect("one\ntw|o\nthree")
	file.open_at(dir .. "/a.txt", 9, 9)
	t:expect("one\ntwo\nthree|")
	file.open_at(dir .. "/a.txt", 0)
	t:expect("|one\ntwo\nthree")
end)

test("files open as Greed shows them, documents outside, and as open_with says", function(t)
	local dir = t:tempdir({ ["notes.txt"] = "hi", ["map.shown"] = "\0\1" })
	greed.fs.write(dir .. "/blob.zip", "PK\3\4\0\0")
	greed.fs.write(dir .. "/report.docx", "PK\3\4\0\0")
	greed.fs.write(dir .. "/tool", "\127ELF\2\1")
	greed.fs.write(dir .. "/setup.exe", "MZ\0\0")
	greed.fs.write(dir .. "/run.sh", "#!/bin/sh\necho hi\n")
	greed.fs.write(dir .. "/open.sh", `echo "$*" >> {dir}/opened`)
	greed.option.set("link-opener", `sh {dir}/open.sh`)
	local file = require("@core").file
	local function how(name: string): string
		return (file.opening(`{dir}/{name}`))
	end
	-- A viewer of the test's own, as the image and pdf plugins add theirs.
	file.opener(function(path: string): boolean
		return string.match(path, "%.shown$") ~= nil
	end, function(): string?
		return nil
	end)
	assert(how("notes.txt") == "text")
	assert(how("map.shown") == "viewer", "a plugin shows it")
	assert(how("report.docx") == "outside", "a document")
	assert(how("blob.zip") == "binary", "nothing shows it, and it isn't handed out unasked")
	assert(how("setup.exe") == "refused", "a program")
	assert(how("run.sh") == "text", "a script reads as text")
	assert(how("new.md") == "text", "one that isn't there yet is new")
	assert(file.opening("/kept/a.bin", "text/plain") == "text", "by its type, before it's there")
	file.open(`{dir}/report.docx`)
	file.open_outside(`{dir}/blob.zip`)
	file.open_outside(`{dir}/tool`)
	file.open_outside(`{dir}/run.sh`)
	local opened = greed.fs.read(dir .. "/opened") or ""
	assert(string.find(opened, "report.docx", 1, true), opened)
	assert(string.find(opened, "blob.zip", 1, true), "asked for: " .. opened)
	assert(not string.find(opened, "tool", 1, true), "a program by its start: " .. opened)
	assert(not string.find(opened, "run.sh", 1, true), "a script: " .. opened)
	file.open_with("docx", { "sh", `{dir}/open.sh`, "with" })
	file.open_with("zip", "outside")
	assert(select(2, file.opening(`{dir}/report.docx`)) == "opens with sh")
	assert(how("blob.zip") == "outside")
	file.open(`{dir}/report.docx`)
	opened = greed.fs.read(dir .. "/opened") or ""
	assert(string.find(opened, "with file://", 1, true), opened)
	file.open_with("exe", "outside")
	assert(how("setup.exe") == "refused", "a program never goes out")
end)

test("open_page opens a web page in the browser, and nothing else", function(t)
	local dir = t:tempdir()
	greed.fs.write(dir .. "/open.sh", `echo "$1" > {dir}/opened`)
	greed.option.set("link-opener", `sh {dir}/open.sh`)
	local core = require("@core")
	core.file.open_page("/kept/a page.html")
	local opened = greed.fs.read(dir .. "/opened")
	assert(opened == "file:///kept/a%20page.html\n", opened)
	greed.fs.remove(dir .. "/opened")
	core.file.open_page("/kept/run-me.sh")
	assert(greed.fs.stat(dir .. "/opened") == nil, "a program isn't opened")
	assert(string.find(table.concat(t:messages(), "\n"), "only a web page", 1, true) ~= nil)
end)

test("open_link runs the link-opener, and shows a link it can't open to copy", function(t)
	local dir = t:tempdir()
	greed.fs.write(dir .. "/open.sh", `echo "$1" > {dir}/opened`)
	greed.option.set("link-opener", `sh {dir}/open.sh`)
	require("@core").file.open_link("https://example.com")
	local opened = greed.fs.read(dir .. "/opened")
	assert(opened == "https://example.com\n", opened)
	assert(#t:floats() == 0, "nothing to show")
	greed.fs.write(dir .. "/fail.sh", "echo 'www-browser: not found' >&2; exit 3")
	greed.option.set("link-opener", `sh {dir}/fail.sh`)
	require("@core").file.open_link("https://example.com/sign-in?token=1")
	local shown = t:floats()[1]
	assert(shown and string.find(shown, "https://example.com/sign-in?token=1", 1, true), shown)
	assert(string.find(shown, "www-browser: not found", 1, true), shown)
	t:keys("y")
	local copied = greed.clipboard.get()
	assert(copied and copied[1] == "https://example.com/sign-in?token=1", copied and copied[1])
	t:keys("q")
	assert(#t:floats() == 0, "q closes it")
	greed.option.set("link-opener", "")
end)

test("a scratch buffer's changes don't count as unsaved, until it's saved as a file", function(t)
	local core = require("@core")
	t:buffer("|abc")
	local buffer = greed.view():buffer()
	core.file.scratch(buffer)
	t:keys("i x esc")
	assert(buffer:modified() and not core.file.unsaved(buffer), "changed, nothing to save")
	local drawn = table.concat(t:draw(80, 5), "\n")
	assert(not string.find(drawn, "[+]", 1, true), drawn)
	-- Saved as a file, it's like any other.
	buffer:save(t:tempdir() .. "/kept.txt")
	t:keys("i y esc")
	assert(core.file.unsaved(buffer), "a file's changes")
	buffer:save()
	t:run("quit")
	assert(t:quitting(), "nothing unsaved")
end)

test("a buffer with no file counts as unsaved only while there's something in it", function(t)
	local core = require("@core")
	local buffer = greed.create_buffer("file", "")
	greed.view():show(buffer)
	t:keys("i x")
	assert(core.file.unsaved(buffer), "something in it")
	t:keys("backspace esc")
	assert(buffer:len() == 0 and buffer:modified(), "typed in, and empty again")
	assert(not core.file.unsaved(buffer), "nothing to save")
	-- A file you emptied is a change.
	t:buffer("|abc")
	local file = greed.view():buffer()
	file:save(t:tempdir() .. "/emptied.txt")
	file:edit(function(e)
		e:delete(0, file:len())
	end)
	assert(core.file.unsaved(file), "the file still has its text")
end)

test("quit goes ahead with only a scratch buffer changed", function(t)
	local core = require("@core")
	t:buffer("|abc")
	core.file.scratch(greed.view():buffer())
	t:keys("i x esc")
	t:run("quit")
	assert(t:quitting(), "quit")
end)

-- What `f` failed with; fails if it didn't.
local function refusal(f: () -> ()): string
	local ok: boolean, err: unknown = pcall(f)
	assert(not ok, "expected a refusal")
	return tostring(err)
end

-- Splits the focused pane, showing its buffer in the new one, and focuses
-- that, as the panes plugin's commands do.
local function split(side: "right" | "down")
	greed.view():split(side, greed.view():buffer()):focus()
end

test("quit in a pane with others beside it closes just that pane, unsaved or not", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a" })
	greed.open(dir .. "/a.txt")
	t:keys("i x esc")
	split("right")
	assert(#greed.tab.current().panes == 2)
	-- Shown in the other pane too.
	t:run("quit")
	assert(not t:quitting(), "the editor goes on")
	assert(#greed.tab.current().panes == 1, "the pane closed")
	-- Shown only in the pane closing: the buffer stays open, unsaved.
	split("right")
	local buffer = greed.view():buffer()
	greed.tab.current().panes[1]:show(greed.create_buffer("file", ""))
	t:run("quit")
	assert(#greed.tab.current().panes == 1 and not t:quitting())
	assert(buffer:valid() and buffer:modified(), "still open, unsaved")
	-- The last pane refuses over it.
	local err = refusal(function()
		t:run("quit")
	end)
	assert(string.find(err, "unsaved changes in", 1, true), err)
end)

test(":wq in a split saves and closes the pane", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a" })
	greed.open(dir .. "/a.txt")
	split("down")
	t:keys("i z esc")
	t:run("save-quit")
	assert(greed.fs.read(dir .. "/a.txt") == "za")
	assert(#greed.tab.current().panes == 1 and not t:quitting())
end)

test("quit in a tab's last pane closes the tab when there are others", function(t)
	t:buffer("|abc")
	greed.tab.new()
	assert(#greed.tab.list() == 2)
	t:run("quit")
	assert(#greed.tab.list() == 1 and not t:quitting())
	t:run("quit")
	assert(t:quitting())
end)

test(":qa names the unsaved files from the project, and :qa! quits anyway", function(t)
	local dir = t:tempdir({ [".git/HEAD"] = "", ["src/a.txt"] = "a", ["b.txt"] = "b" })
	greed.project.set_root(dir)
	greed.open(dir .. "/src/a.txt")
	t:keys("i x esc")
	greed.open(dir .. "/b.txt")
	t:keys("i y esc")
	local err = refusal(function()
		t:run("quit-all")
	end)
	assert(
		string.find(
			err,
			"unsaved changes in src/a.txt, b.txt - :wa saves them, :qa! quits anyway",
			1,
			true
		),
		err
	)
	assert(not string.find(err, dir, 1, true), err)
	greed.run("quit-session", { force = true })
	assert(t:quitting())
end)

test(":wa saves every file, and :wqa saves them and quits", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a", ["b.txt"] = "b" })
	greed.open(dir .. "/a.txt")
	t:keys("i x esc")
	greed.open(dir .. "/b.txt")
	t:keys("i y esc")
	t:run("save-all")
	assert(greed.fs.read(dir .. "/a.txt") == "xa" and greed.fs.read(dir .. "/b.txt") == "yb")
	assert(not t:quitting())
	t:keys("i z esc")
	t:run("save-quit-all")
	assert(greed.fs.read(dir .. "/b.txt") == "yzb", (greed.fs.read(dir .. "/b.txt")))
	assert(t:quitting())
end)

test(":wa says when a buffer has no file to save to", function(t)
	t:buffer("|abc")
	t:keys("i x esc")
	local err = refusal(function()
		t:run("save-all")
	end)
	assert(string.find(err, "an unnamed buffer has no file", 1, true), err)
end)

test("quit-ask asks to save, not save or cancel", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a" })
	greed.open(dir .. "/a.txt")
	t:keys("i x esc")
	t:run("quit-ask")
	local shown = t:floats()[1]
	assert(string.find(shown, "Don't save", 1, true), shown)
	t:keys("esc")
	assert(not t:quitting() and #t:floats() == 0, "cancelled")
	t:run("quit-ask")
	t:keys("d")
	assert(t:quitting(), "quit without saving")
	assert(greed.fs.read(dir .. "/a.txt") == "a")
end)

test("quit-ask leaves from a split too, as VS Code's ctrl-q quits", function(t)
	t:buffer("|abc")
	split("right")
	t:run("quit-ask")
	assert(t:quitting(), "quit, not just the pane")
end)

test("quit-ask saves first when asked to", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a" })
	greed.open(dir .. "/a.txt")
	t:keys("i x esc")
	t:run("quit-ask")
	t:keys("s")
	assert(greed.fs.read(dir .. "/a.txt") == "xa")
	assert(t:quitting())
end)

test(":bc shows the file you were in before, like closing an editor tab", function(t)
	local dir = t:tempdir({ ["a.txt"] = "a", ["b.txt"] = "b", ["c.txt"] = "c" })
	greed.open(dir .. "/a.txt")
	greed.open(dir .. "/b.txt")
	greed.open(dir .. "/c.txt")
	greed.open(dir .. "/a.txt")
	t:run("buffer-close")
	assert(greed.view():buffer():path() == dir .. "/c.txt", greed.view():buffer():path())
end)

local files = require("@core").file

-- Waits on the file `path` opens as in a spawned task, as a program run
-- through `greed edit --wait` does; the outcome comes in the table.
local function waiting_on(path: string): { outcome: string? }
	greed.open(path)
	local buffer = greed.view():buffer()
	local got: { outcome: string? } = {}
	greed.spawn(function()
		got.outcome = files.wait(buffer)
	end)
	return got
end

test(":q in a file a program waits on ends the wait, and doesn't quit", function(t)
	local dir = t:tempdir({ ["msg"] = "fix" })
	local got = waiting_on(dir .. "/msg")
	assert(files.waited(greed.view():buffer()))
	t:run("quit")
	t:wait_for(function()
		return got.outcome ~= nil
	end)
	assert(got.outcome == "done", tostring(got.outcome))
	assert(not t:quitting(), "still running")
	assert(not files.waited(greed.view():buffer()))
end)

test(":q refuses over unsaved changes in it, :wq saves and ends the wait", function(t)
	local dir = t:tempdir({ ["msg"] = "fix" })
	local got = waiting_on(dir .. "/msg")
	t:keys("g l a ! esc")
	local ok, err = pcall(function()
		t:run("quit")
	end)
	assert(not ok and string.find(tostring(err), "unsaved changes", 1, true), tostring(err))
	assert(got.outcome == nil, "still waiting")
	t:run("save-quit")
	t:wait_for(function()
		return got.outcome ~= nil
	end)
	assert(got.outcome == "done" and greed.fs.read(dir .. "/msg") == "fix!")
	assert(not t:quitting(), "still running")
end)

test(":cq stops the program; elsewhere it says nothing waits", function(t)
	local dir = t:tempdir({ ["msg"] = "fix" })
	local got = waiting_on(dir .. "/msg")
	t:run("quit-abort")
	t:wait_for(function()
		return got.outcome ~= nil
	end)
	assert(got.outcome == "aborted", tostring(got.outcome))
	local ok, err = pcall(function()
		t:run("quit-abort")
	end)
	assert(not ok and string.find(tostring(err), "no program waits", 1, true), tostring(err))
end)

test("closing a file a program waits on ends the wait", function(t)
	local dir = t:tempdir({ ["msg"] = "fix" })
	local got = waiting_on(dir .. "/msg")
	files.close(greed.view():buffer())
	t:wait_for(function()
		return got.outcome ~= nil
	end)
	assert(got.outcome == "done", tostring(got.outcome))
end)

test("open_link opens only web and mail links outside; a file link opens here", function(t)
	t:buffer("|x")
	local dir = t:tempdir({ ["a b.txt"] = "here\n" })
	greed.fs.write(dir .. "/open.sh", `echo "$1" > {dir}/opened`)
	greed.option.set("link-opener", `sh {dir}/open.sh`)
	require("@core").file.open_link("javascript:alert(1)")
	require("@core").file.open_link("vscode://x")
	assert(greed.fs.read(dir .. "/opened") == nil, "neither went to the opener")
	assert(
		string.find(table.concat(t:messages(), "\n"), "only http, https and mailto", 1, true) ~= nil
	)
	require("@core").file.open_link(`file://{dir}/a%20b.txt`)
	assert(greed.view():buffer():path() == `{dir}/a b.txt`, tostring(greed.view():buffer():path()))
	greed.option.set("link-opener", "")
end)

test("a plugin's link scheme opens its links in Greed", function(t)
	t:buffer("|x")
	local opened = {}
	core.file.link_scheme("Thing", function(uri)
		table.insert(opened, uri)
	end)
	core.file.open_link("thing:42")
	core.file.open_link("THING:43")
	assert(table.concat(opened, " ") == "thing:42 THING:43", table.concat(opened, " "))
	assert(#t:messages() == 0, t:messages()[1])
end)

test(":bd on an untitled buffer closes it quietly, and :q's hint fits what's unsaved", function(t)
	t:buffer("|")
	t:run("buffer-close")
	assert(#greed.errors() == 0, greed.errors()[1] and greed.errors()[1].message or "")
	t:buffer("|x")
	greed.view():buffer():edit(function(e)
		e:insert(0, "typed")
	end)
	local ok, err = pcall(function()
		t:run("quit")
	end)
	local said = if ok then table.concat(t:messages(), "\n") else tostring(err)
	assert(string.find(said, ":w PATH saves it", 1, true), said)
end)

test(":e and :w take a relative path from the project you're in", function(t)
	t:buffer("|x")
	local dir = t:tempdir({ ["inside.txt"] = "in the project\n" })
	local before = greed.project.current().root
	greed.project.set_root(dir)
	t:run("open", { "inside.txt" })
	assert(
		greed.view():buffer():path() == `{dir}/inside.txt`,
		tostring(greed.view():buffer():path())
	)
	t:run("save", { "copy.txt" })
	assert(greed.fs.read(`{dir}/copy.txt`) == "in the project\n", "written in the project")
	greed.project.set_root(before)
end)

test(
	":e! loads the file again, :e on a folder says how to find a file, :w !cmd says what to use",
	function(t)
		local dir = t:tempdir({ ["a.txt"] = "disk\n" })
		greed.open(`{dir}/a.txt`)
		greed.view():buffer():edit(function(e)
			e:insert(0, "typed ")
		end)
		greed.run("open", { force = true, wait = true })
		assert(greed.view():buffer():text() == "disk\n", greed.view():buffer():text())
		local ok, err = pcall(function()
			t:run("open", { dir })
		end)
		assert(not ok and string.find(tostring(err), "is a folder", 1, true), tostring(err))
		ok, err = pcall(function()
			t:run("save", { "!cat" })
		end)
		assert(not ok and string.find(tostring(err), ":%!cmd", 1, true), tostring(err))
		assert(greed.fs.stat(`{dir}/!cat`) == nil, "no file called !cat")
	end
)

test("saving an untitled buffer asks where to save it", function(t)
	local dir = t:tempdir({})
	t:buffer("|")
	greed.view():buffer():edit(function(e)
		e:insert(0, "new text\n")
	end)
	t:keys(": w enter")
	t:type(`{dir}/named.txt`)
	t:keys("enter")
	t:wait_for(function()
		return greed.fs.read(`{dir}/named.txt`) ~= nil
	end)
	assert(greed.fs.read(`{dir}/named.txt`) == "new text\n")
	assert(greed.view():buffer():path() == `{dir}/named.txt`, "the buffer is that file now")
end)

test(":file-rename moves the file and its buffer; :file-delete asks for y first", function(t)
	local dir = t:tempdir({ ["old.txt"] = "kept\n" })
	greed.open(`{dir}/old.txt`)
	t:run("file-rename", { "new.txt" })
	assert(
		greed.fs.read(`{dir}/new.txt`) == "kept\n" and greed.fs.stat(`{dir}/old.txt`) == nil,
		"moved"
	)
	assert(greed.view():buffer():path() == `{dir}/new.txt`, "the buffer went along")
	greed.view():buffer():edit(function(e)
		e:insert(0, "x")
	end)
	local ok, err = pcall(function()
		t:run("file-rename", { "other.txt" })
	end)
	assert(not ok and string.find(tostring(err), "unsaved changes", 1, true), tostring(err))
	t:run("save")
	t:keys(": f i l e - d e l e t e enter n")
	assert(greed.fs.stat(`{dir}/new.txt`), "kept without y")
	t:keys(": f i l e - d e l e t e enter y")
	assert(greed.fs.stat(`{dir}/new.txt`) == nil, "deleted with y")
end)

test(
	"edit_text applies what's edited on :w or :q, stays open when that fails, and :cq leaves",
	function(t)
		local applied: { string } = {}
		local fail = true
		local function edit(text: string): greed.Buffer
			core.file.edit_text(text, {
				title = "thing",
				apply = function(edited: string): string?
					table.insert(applied, edited)
					return if fail then "it broke" else nil
				end,
			})
			local buffer = greed.view():buffer()
			assert(buffer:kind() == "edit" and buffer:text() == text, buffer:text())
			return buffer
		end
		local function change(buffer: greed.Buffer, to: string)
			buffer:edit(function(e)
				e:replace(0, #buffer:text(), to)
			end)
		end

		local buffer = edit("a")
		t:run("save")
		t:wait_for(function()
			return not buffer:valid()
		end, 2000)
		assert(#applied == 0, "nothing changed, nothing applied")

		buffer = edit("a")
		change(buffer, "b")
		t:run("save")
		t:wait_for(function()
			return #applied == 1
		end, 2000)
		assert(buffer:valid() and greed.view():buffer() == buffer, "a failed apply stays open")
		fail = false
		change(buffer, "c")
		t:run("quit")
		t:wait_for(function()
			return not buffer:valid()
		end, 2000)
		assert(applied[2] == "c", applied[2])

		buffer = edit("a")
		change(buffer, "d")
		core.file.finish(buffer, "aborted")
		t:wait_for(function()
			return not buffer:valid()
		end, 2000)
		assert(#applied == 2, ":cq applies nothing")
	end
)
