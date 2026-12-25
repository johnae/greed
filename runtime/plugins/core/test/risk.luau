local test = require("@greed/test")
local core = require("@core")

local risk = core.risk

test("command lines that change or destroy something say why; the rest say nothing", function()
	for _, line in
		{
			"ls -la",
			"git status",
			"git log --oneline | head",
			"curl https://example.com",
			"jj log",
			"FOO=1 echo hi",
		}
	do
		assert(risk.of(line) == nil, line)
	end
	local cases: { [string]: string } = {
		["rm -rf build"] = "deletes",
		["sudo rm -r /tmp/x"] = "deletes",
		["git push --force origin main"] = "pushes over",
		["git push"] = "sends commits",
		["make && git reset --hard HEAD~1"] = "throws away",
		["curl -X DELETE https://api/x"] = "DELETE",
		["curl -XPOST https://api/x"] = "POST",
		["curl --data '{}' https://api/x"] = "sends data",
		["echo $(kill 12)"] = "stops",
		["env FOO=1 terraform apply"] = "infrastructure",
		["jj git push"] = "sends changes",
	}
	for line, says in cases do
		local why = risk.of(line)
		assert(why and string.find(why, says, 1, true), `{line}: {why}`)
	end
end)

test("a plugin's rules go with it", function(t)
	local greed = require("@greed")
	local dir = t:tempdir({
		["frob/plugin.toml"] = 'name = "frob"\nrequires = ["core"]\n',
		["frob/init.luau"] = 'require("@core").risk.rule("frob", function() return "frobs" end)\nreturn {}\n',
	})
	greed.plugin.load(dir .. "/frob")
	assert(risk.of("frob it") == "frobs", tostring(risk.of("frob it")))
	greed.plugin.unload("frob")
	assert(risk.of("frob it") == nil)
end)

test("command lines that only look, or build and test, are safe; anything else isn't", function()
	for _, line in
		{
			"ls -la",
			"rg -n 'fn draw' crates | head -30",
			"git log --oneline -5 && git status",
			"git -C sub diff HEAD~1",
			"jj log --limit 3; jj st",
			"sed -n '10,20p' src/main.rs",
			"find . -name '*.rs' | wc -l",
			"cargo test -q -p greed-core 2>&1 | tail",
			"grep -rn x src >/dev/null",
			"cat $(ls *.md)",
			"cd crates && ls",
			"ps aux | head -20",
			"sqlite3 shop.db .schema",
			"sqlite3 -header -column shop.db 'select name, price from products limit 5'",
			'sqlite3 shop.db "with t as (select 1) select * from t"',
			"sqlite3 -readonly shop.db 'select 1'",
			[[ps -eo pid,pcpu,comm | awk 'NR>1{print $1","$2","$3}' | head -11]],
			[[awk -v lvl="WARN" '$2==lvl' app.log | tail -n 15 | tac]],
			[[awk -F, '{ c[$3]++ } END { for (p in c) print p","c[p] }' app.log]],
			[[awk '{ printf "%s,%.1f\n", $1, ($2 > 0 ? $3 * 100 / $2 : 0) }' /proc/meminfo]],
			[[awk '{ printf "%s -> %s|%s\n", $1, $2, $3 }' app.log]],
			[[awk '{ print ($1 > 5 || $2 > 5) }' app.log]],
			[[awk 'END { print "A"
  if (n > 1) x = 1 }' app.log]],
			[[{ echo "time,level"; tail -n 5 app.log; }]],
		}
	do
		assert(risk.safe(line), line)
	end
	for _, line in
		{
			"rm x",
			"ls > files.txt",
			"cat a >> b",
			"sed -i 's/a/b/' x",
			"sed -i.bak 's/a/b/' x",
			"find . -name '*.o' -delete",
			"find . -exec rm {} +",
			"git push",
			"git branch -D old",
			"jj abandon",
			"cargo clippy --fix",
			"git stash",
			"git reflog expire --all",
			"git branch --unset-upstream",
			"date 12251200",
			"sort -o out.txt in.txt",
			"ls | xargs rm",
			"cat $(rm x)",
			"sudo ls",
			"python3 script.py",
			"echo hi | tee out",
			"sqlite3 shop.db 'delete from products'",
			"sqlite3 shop.db 'with t as (select 1) delete from products'",
			"sqlite3 shop.db \"select writefile('x', 'y')\"",
			"sqlite3 shop.db '.output x'",
			"sqlite3 shop.db '.shell rm x'",
			"sqlite3 -cmd '.shell rm x' shop.db 'select 1'",
			"sqlite3 shop.db",
			"sqlite3 shop.db 'select 1; drop table products'",
			[[awk '{ print > "out.txt" }' app.log]],
			[[awk '{ print | "sh" }' app.log]],
			[[awk 'BEGIN { system("rm x") }']],
			[[awk 'BEGIN { "date" | getline d }']],
			"awk -f prog.awk app.log",
			[[awk '{ print $1, $2 > $3 }' app.log]],
			[[awk '{ print ($1) > "out" }' app.log]],
			[[awk '{ print $1,
  $2 > "out" }' app.log]],
			"{ echo hi; rm x; }",
			"",
		}
	do
		assert(not risk.safe(line), line)
	end
end)

test("a line that hides what it runs, or has a flag that runs or writes, isn't safe", function()
	for _, line in
		{
			[[echo "$(touch x)"]],
			[[echo "`touch x`"]],
			[[echo \' ; touch x ; echo \']],
			[[echo "\"" ; touch x ; echo "\""]],
			[[echo "\" > x"" > x]],
			"echo a # '\ntouch x # '",
			"cat <<E\n'\nE\ntouch x\n'",
			[[echo $'\'' ; touch x ; echo '']],
			[[echo "$(case a in a) touch x;; esac)"]],
			'echo "$(echo # )\ntouch x)"',
			"echo `echo #`; touch x",
			"$(echo touch) ls",
			"sort $(echo -ox) a",
			"f=-ox; sort $f a",
			"sort {-o,x} a",
			"ls | xargs sort",
			"PATH=. ls",
			"PATH=.; ls",
			"env; ls",
			"env -S'touch x' ls",
			"./ls",
			"/tmp/cat x",
			"echo hi >&x",
			"echo hi >|x",
			"echo hi &>x",
			"fd -x touch",
			"fd . -Hx touch --help",
			"fd . --exec-batch touch",
			"rg --pre ./x a",
			"bat --pager ./x a",
			"tree -o x",
			"uniq a x",
			"date -s 12:00",
			"sort -uo x a",
			"sort --compress-prog=./x a",
			"sed -n 'w x' a",
			"sed 's/a/b/e' a",
			"sed 's/a/b/w x' a",
			"sed '1e touch x' a",
			"sed 's/a/[/e;#]/' a",
			"sed -e p -e 'w x' a",
			"sed -f x a",
			"gawk -i inplace '{ print }' a",
			"awk -ox '{ print }' a",
			"git diff --output=x",
			"git -c core.pager=./x log",
			"git --exec-path=. status",
			"git grep -O./x a",
			"jj log --config ui.pager=./x",
			"jj diff --tool ./x",
			"go env -w GOFLAGS=-x",
			"go test -exec ./x",
			-- Where bash reads the line another way.
			"echo `echo '` ; touch x ; echo `echo '`",
			"((ls #)); touch x",
			"ls() { ls | ls & }; ls",
			"a='x[$(touch x)]'; echo $[a]",
			"a='x[$(touch x)]'; echo \"$((a))\"",
			"f=-ox; sort $\\\nf a",
			'echo "$\\\n(touch x)"',
			"echo hi >&1\rx",
			"sort <(ls) cat -ox",
			'uniq a "2">/dev/null',
			"uniq a {",
			"sort *",
			"sort -* a",
			"if ls; then rm x; fi",
			"xargs -a ls touch x",
			"xargs -I ls ls",
			"nohup ls",
			-- Flags and words that run or write.
			"test -v 'a[$(touch x)]'",
			"[ -v 'a[$(touch x)]' ]",
			"printf -v PATH .; ls",
			"bat --generate-config-file",
			"bat --color=never cache --clear",
			"uniq -- a -x",
			"uniq - x",
			"uniq a*",
			"sed 's/[[:alpha:]/]/e;s/a/b/' a",
			[[awk '{ print /"/ > "out" }' a]],
			[[awk '{ print /;/ > "out" }' a]],
			[[awk '{ print /(/ > "out" }' a]],
			'awk \'{ print 1, # "\n2 > "out" }\' a',
			"awk '{ print 1 ?\n1 : 2 > \"out\" }' a",
			"gawk -nf prog a",
			"awk -nf prog a",
			"sqlite3 shop.db 'select 1' '.shell touch x'",
			"sqlite3 shop.db 'select 1' -cmd '.shell touch x'",
			"sqlite3 shop.db < script.sql",
			"git stash show -p --output=x",
			"git stash list --output=x",
			"git reflog --output=x",
			"jj --at-op log abandon",
			"cargo -Z build run",
			"go test -coverprofile=x ./...",
			"go test -c",
			"go build -ldflags='-extld ./x'",
			"go vet -fix ./...",
			"docker run x --help",
		}
	do
		assert(not risk.safe(line), line)
	end
	for _, line in
		{
			[[echo "it's $(date)"]],
			[[grep "a\|b" x 2>/dev/null; ls &>/dev/null]],
			[[grep a\|b x 2>&1 | head # the first]],
			"LC_ALL=C sort -u a",
			"f=a; cat $f",
			"command -v jq && jq --version",
			"ls | xargs cat",
			"date +%s; date -d yesterday",
			"sed -n '/CommitRef` type/,$p' a",
			"sed -e 's/a[^b]*/\\1/g;2,5d' -e '$!N' a",
			"git branch -vv; git remote -v; git stash list",
			"jj log -T 'if(a, \"$x > y\")'",
			"jj --no-pager diff --from a --to b",
			"cargo -q test 2>&1 | tail -5",
			"ls | xargs -n 1 cat; ls | xargs -I{} cat {}",
			"timeout 20 ls",
			"[ -f a ] && printf '%s\\n' a",
			"wc -l < a; uniq <a b",
			"grep x *.md",
			"ls \\\n  -la",
			"echo `ls` b",
			"sed 's/[[:alpha:][:digit:]_]/x/' a",
			"awk '{ print $1 / $2 }' a",
		}
	do
		assert(risk.safe(line), line)
	end
end)

test("a line only looks inside a folder when every file it may read is there", function()
	local function inside(path: string): boolean
		return core.project.inside(core.project.resolve(path, "/work/shop"), "/work/shop")
	end
	for _, line in
		{
			"jj log -r 'ancestors(@, 5)' --no-graph",
			"jj bookmark list -T 'name ++ \"\\t\" ++ target'",
			"jj help -k templates | sed -n '/CommitRef` type/,$p' | head -40",
			"git diff main..@ -- src/a.rs 2>/dev/null",
			"cd src && ls *.rs | wc -l",
			"cat /work/shop/a.txt ./b.txt src/../c.txt",
			"grep -rn 'a.*b' src",
			"ps aux | grep server",
			"jj git push --help",
			"grep -rfwords.txt src",
			"rg '--glob=src/*.rs' TODO",
			"ps -ef",
		}
	do
		assert(risk.looks(line, inside), line)
	end
	for _, line in
		{
			"cat /etc/passwd",
			"cat ~/.ssh/id_ed25519",
			"cat ~root/x",
			"cat ../secret",
			"cat src/../../secret",
			"cat .?/x",
			"cat $HOME/.ssh/id_ed25519",
			"cat $(echo /etc/passwd)",
			"cat < /etc/passwd",
			"echo /etc/passwd | xargs cat",
			"printf '\\057etc/passwd' | xargs cat",
			"cd && cat .ssh/id_ed25519",
			"cd - && ls",
			"cd .. && ls",
			"grep -f/etc/passwd x",
			"grep --file=/etc/passwd x",
			"grep --file=../secret x",
			"grep -rf/etc/passwd x",
			"grep -rf../secret x",
			"jj log --repository=../other",
			"sort --files0-from=list",
			"git -C .. log",
			"git -C sub log",
			"cd sub && git status",
			"jj -R sub log",
			"sqlite3 file:%2e%2e/x.db 'select 1'",
			"sqlite3 a.db \"select ReadFile('/etc/passwd')\"",
			"sqlite3 a.db \"select data from fsdir('/etc/passwd')\"",
			"sqlite3 file:/etc/x.db 'select 1'",
			"sqlite3 a.db \"select readfile('/etc/passwd')\"",
			"jq -n env",
			"jq -n '$ENV.TOKEN'",
			"jq -nf show.jq",
			"jq -n 'import \"../../x\" as $x; $x'",
			'awk \'BEGIN { print SYMTAB["ENV" "IRON"]["TOKEN"] }\'',
			"ps -axE",
			"ps -eo environ",
			"jj log -T 'config(\"x\")'",
			"awk 'BEGIN { print ENVIRON[\"TOKEN\"] }'",
			"ps auxe",
			"git config --list",
			"cargo test",
			"go build",
			"make",
			"rm x",
			"ls > x",
		}
	do
		assert(not risk.looks(line, inside), line)
	end
end)

test("a line's kinds of command are named, unless it could be anything", function()
	local function inside(path: string): boolean
		return core.project.inside(core.project.resolve(path, "/work/shop"), "/work/shop")
	end
	local cases: { [string]: string } = {
		["cargo test -q -p shop 2>&1 | tail -5"] = "cargo test",
		["make && make install && cargo build"] = "make, make install, cargo build",
		["npm run test -- --watch"] = "npm run test",
		["gh pr merge 12"] = "gh pr merge",
		["git commit -m 'a; b'"] = "git commit",
		["docker compose up -d"] = "docker compose up",
		["make test deploy -j4"] = "make test deploy",
		["jj git fetch"] = "jj git fetch",
	}
	for line, named in cases do
		local kinds = risk.kinds(line, inside)
		assert(kinds and table.concat(kinds, ", ") == named, line)
	end
	for _, line in
		{
			"python3 deploy.py",
			"sh -c make",
			"docker exec web sh",
			"docker compose exec web sh",
			"cargo run",
			"npm run",
			"npm exec x",
			"nix develop -c make",
			"./deploy prod",
			"make -f other.mk",
			"cargo test > out.txt",
			"cargo test $X",
			"cargo test --manifest-path=/etc/x/Cargo.toml",
			"PATH=. make",
			"sudo make",
			"make; eval x",
			"gh --repo x pr merge",
			-- Allowing one of these would allow what its name doesn't say.
			"cargo test --config 'target.x.runner=\"sh\"'",
			"go test -exec sh",
			"git log --output=x",
			"git config user.name x",
			"git checkout main",
			"git rebase main",
			"git fetch --upload-pack=x",
			"jj new --config ui.editor=x",
			"jj util gc",
			"jj config set --user a b",
			"npm_config_script_shell=x npm run test",
			"make test SHELL=x",
			"make test --eval=x",
			"find src -exec x",
			"rg x --pre sh",
			"echo x | tee notes",
			"curl localhost",
			"gh api user",
			"gcloud compute instances list",
			"ls",
		}
	do
		assert(risk.kinds(line, inside) == nil, line)
	end
end)

test("a risky command in quotes or a substitution still says why", function()
	for _, line in { [[echo "$(rm -rf x)"]], "echo `rm -rf x`", [["rm" -rf x]], [[r\m -rf x]] } do
		assert(risk.of(line), line)
	end
	assert(risk.of([[echo 'rm -rf x; rm y']]) == nil, "only text")
end)

test("a risky command says why behind flags, redirections and shell words too", function()
	for _, line in
		{
			"git -C sub push --force",
			"git -c a.b=c reset --hard",
			"jj -R sub git push",
			"nice -n 10 rm -rf x",
			"timeout -k 5 30 rm x",
			"ls | xargs -n 1 rm",
			"env -u A rm x",
			"if true; then rm x; fi",
			"for f in a b; do rm $f; done",
			"! rm x",
			">log rm x",
			"find . -name '*.o' -delete",
			"find . -exec rm {} +",
			"curl -sX DELETE https://api/x",
			"curl -sXPOST https://api/x",
			"curl -d@body https://api/x",
		}
	do
		assert(risk.of(line), line)
	end
	for _, line in { "git -C push log", "curl -sSL -H 'X-Data: 1' https://api/x" } do
		assert(risk.of(line) == nil, line)
	end
end)

test("a plugin says which of its program's commands are safe", function(t)
	local greed = require("@greed")
	local dir = t:tempdir({
		["frob/plugin.toml"] = 'name = "frob"\nrequires = ["core"]\n',
		["frob/init.luau"] = 'require("@core").risk.safe_when("frob", function(words) '
			.. 'return words[2] == "show" end)\nreturn {}\n',
	})
	assert(not risk.safe("frob show"))
	greed.plugin.load(dir .. "/frob")
	assert(risk.safe("frob show") and not risk.safe("frob burn"))
	greed.plugin.unload("frob")
	assert(not risk.safe("frob show"))
end)

test("asking a program Greed knows for its --help or --version only looks", function()
	for _, line in { "jj git push --help", "git push --help", "rm -rf --help" } do
		assert(risk.of(line) == nil, line)
	end
	assert(risk.safe("jj git push --help"), "jj's help is safe")
	assert(risk.safe("jj --version && jj log --limit 5"), "and so is its version")
	assert(risk.of("rm -rf --version") == nil)
	assert(not risk.safe("my-script --help"), "a program Greed doesn't know may not answer it")
	-- After --, --help is an argument like any other.
	assert(risk.of("rm -rf -- --help"), "rm -- --help deletes a file")
end)

test("a config says which of a program's commands only look, as the docs show", function()
	assert(not risk.safe("gh pr list"), "unknown, it asks")
	risk.safe_when("gh", function(words)
		return words[3] == "list" or words[3] == "view" or words[3] == "status"
	end)
	assert(risk.safe("gh pr list --json number | jq length"), "its reads run")
	assert(not risk.safe("gh pr merge 12"), "the rest asks")
end)
