-- Grammars Greed doesn't have built in, downloaded the first time a file in
-- their language opens and kept in the cache folder after that. Each is a
-- WebAssembly file from the grammar's own releases, checked against the
-- checksum below, with the queries from the same version of its
-- repository, their capture names changed to Greed's.
--
-- Turn downloading off with `greed.option.set("grammar-download", false)`;
-- grammars already downloaded still load. `:grammar-fetch NAME` downloads
-- one ahead of time.

local greed = require("@greed")

greed.option.define({
	name = "grammar-download",
	doc = "Download the grammar for a language Greed has none for when a file in it opens",
	default = true,
})

export type Source = {
	--- The GitHub repository, e.g. "tree-sitter/tree-sitter-ruby".
	repo: string,
	--- The release tag the grammar and its queries come from.
	version: string,
	sha256: string,
	--- The grammar's own name, when it isn't the language's with "-" as "_".
	symbol: string?,
	--- Languages whose queries come first, like C's for C++.
	inherits: { string }?,
	--- Where the WebAssembly file is, instead of the release.
	url: string?,
	--- Where the queries are, with "{kind}" for "highlights" or
	--- "injections", instead of the repository.
	queries: string?,
}

local M = {}

local function tree_sitter(name: string, version: string, sha256: string): Source
	return { repo = `tree-sitter/tree-sitter-{name}`, version = version, sha256 = sha256 }
end

--- The grammars Greed knows where to get, by language.
M.sources = {
	cpp = tree_sitter(
		"cpp",
		"v0.23.4",
		"174eb0deb75b2ec7881bcacda9f995648d8e683956e5c2267e69ab6dc503fcbf"
	),
	css = tree_sitter(
		"css",
		"v0.25.0",
		"8a23977fe271357cce6f254ef88c9bebf3854602d8046605aef6a45c02135c59"
	),
	html = tree_sitter(
		"html",
		"v0.23.2",
		"c48fcd82c7ea8bf943180088ba7f28c48b2bb5287874179168bf9d31e394cf85"
	),
	java = tree_sitter(
		"java",
		"v0.23.5",
		"4fdeac4ca6ca089f06c6f7e562abcac1733cd465728cc7031ebb73c2019122c4"
	),
	ruby = tree_sitter(
		"ruby",
		"v0.23.1",
		"09a96427d7c72f0613ed470cd9812223fc4a91d6a9c025c0235cc6bd59ff96f4"
	),
	haskell = tree_sitter(
		"haskell",
		"v0.24.1",
		"ea89cb1199b1ca2102e273b27239e795baff17248128a9bcd3c3825ac17d8cc0"
	),
	["c-sharp"] = tree_sitter(
		"c-sharp",
		"v0.23.5",
		"6f69e1cae44e1c32c1eccc170dc5a9778fb94ff716f71113fe1f8c4299aa2f40"
	),
	scala = tree_sitter(
		"scala",
		"v0.26.2",
		"37d7fe5a91ca98941dc05493b0c05a0df0f36df5035890fa00b02497c68aaac3"
	),
	regex = tree_sitter(
		"regex",
		"v0.25.0",
		"e63c28e3a023614e14f2086b0d818e190239ebe5b2fcce7e64a9940091d83a79"
	),
	jsdoc = tree_sitter(
		"jsdoc",
		"v0.25.0",
		"5530e630fd42424b1c026ec4b2b260ff1b73b78b7040239ac33d4be22a9b2271"
	),
	julia = tree_sitter(
		"julia",
		"v0.25.0",
		"b20da9dc7d7334e2cae034ca4974dd09c94be8c0a524df1fc194b545bc2f49f5"
	),
	ocaml = tree_sitter(
		"ocaml",
		"v0.26.0",
		"bfa3eef92b9d3cc1117aa486d46ecb06c98a3a28c1747660aaa5851df5e4530c"
	),
} :: { [string]: Source }
M.sources.cpp.inherits = { "c" }

-- HCL, which Terraform and OpenTofu files are written in. The grammar has
-- no queries of its own; Helix's (same license as Greed) fit it.
M.sources.hcl = {
	repo = "tree-sitter-grammars/tree-sitter-hcl",
	version = "v1.2.0",
	sha256 = "2f9acf63e7c263215f283e2cf0f4ebbb9bfa77f58e18fa42b91094be201372a7",
	symbol = "hcl",
	queries = "https://raw.githubusercontent.com/helix-editor/helix/ba40e547426b0f9896c8bdc699a4ab11f2b37dbc/runtime/queries/hcl/{kind}.scm",
}
-- Diffs and patches, as `git diff` and `jj diff --git` print them.
M.sources.diff = {
	repo = "the-mikedavis/tree-sitter-diff",
	version = "v0.2.0",
	sha256 = "81235a285f2964d33767cc76e9511c6694050b73a099afe4c3e401e5f87f9587",
}
M.sources.terraform = M.sources.hcl
M.sources["terraform-vars"] = M.sources.hcl

-- Grammars other languages borrow (their `grammar`), each with the
-- queries of its own release.
M.sources["embedded-template"] = tree_sitter(
	"embedded-template",
	"v0.25.0",
	"d15bbf3cb90901d0372b5599761c7a1ada344a0f11573c173ace7042636a6174"
)
M.sources.ql =
	tree_sitter("ql", "v0.23.1", "f7f01c27f942a76ffceb30cb194fe669f81a21971126a57d9bf876bdaffa85dc")

-- One from the tree-sitter-grammars organisation, whose queries are in
-- the `queries` folder when not at the top.
local function grammars(name: string, version: string, sha256: string, queries: string?): Source
	local repo = `tree-sitter-grammars/tree-sitter-{name}`
	local folder = queries and `https://raw.githubusercontent.com/{repo}/{version}/{queries}`
	return {
		repo = repo,
		version = version,
		sha256 = sha256,
		queries = folder and folder .. "/{kind}.scm",
	}
end

M.sources.query = grammars(
	"query",
	"v0.8.0",
	"c3458fa2de98b4470f3e650a43f7601c97a73eafc02cce553d7c430637f262b2",
	"queries/query"
)
M.sources.xml = grammars(
	"xml",
	"v0.7.0",
	"9950327f8542a3d563fe4192aa05986a53e6fd6adca518cbb1a1699cbc8970ad",
	"queries/xml"
)
M.sources.requirements = grammars(
	"requirements",
	"v0.6.1",
	"35af73ba57bb324b588dc48ce7b788a5081e415cdd92062fda830eb3d14f3eb9"
)

-- Grammars that publish no WebAssembly of their own, built at the
-- revisions Helix uses and released by Greed with Helix's queries
-- (dist/grammars.txt).
local BUILT = "grammars-1"
for name, sha256 in
	{
		commonlisp = "c5dce5f55c5acf903594b53b648481b890770eadbdbd77d9bb2293e35b28e65b",
		gitattributes = "2292a3815899cd5b6043f6b38da15420060bf8fcb98bf0883f8664f639bb600a",
		gitignore = "64c755890ede296c5f4e4f0e3d92cf84203b10412743621603aff303de890bbb",
		["glimmer-javascript"] = "c025f9e2976f807369e5d3474702ac4b0d61588eca75e59b387d1e501d144af0",
		["glimmer-typescript"] = "6f0a980ee2e17ccb572f42a5322c8a5b01219f0f3498925cdbcb7081e43bb431",
		gotmpl = "25d8d5c2aa53e6f39bd5747fad41f177e17c6ac034913b1ac67d881921d4413c",
		ini = "04f80fde1a3a67dda12ab6150cba216459419c44bb19004940314900d742dd55",
		["janet-simple"] = "af771fe0952d0730578122867668b3443fffd32ad410cc97bf70a39dab7d53c4",
		jinja2 = "6c91ede1fde791b149717b4ffbb354148fc46ae34b46ea908e3e7233fe023794",
		proto = "bab4a6268209a501ceda995d18b6426f641d649d1cf93e532cbc9b8cc70db236",
		qmljs = "f2c9235a4f21a2fb7303d8d7e1cb907e3a816c0f57155ee62e374bda7bf863f1",
		["robots-txt"] = "dab04825619d296ed821620e76f30e6f3fac1eec84b61e62768ca2189ec1e522",
		scheme = "01d35cd2c3b5e6730dccb6ecfcb3594c595954bde7f9b99de3ecfd141fb5c7bf",
	} :: { [string]: string }
do
	local base = `https://github.com/johnae/greed/releases/download/{BUILT}/{name}`
	M.sources[name] = {
		repo = "johnae/greed",
		version = BUILT,
		sha256 = sha256,
		url = base .. ".wasm",
		queries = base .. ".{kind}.scm",
	}
end

-- The sources above, frozen so no plugin can point one somewhere else.
local LISTED: { [string]: Source } = table.clone(M.sources)
for _, source in LISTED do
	if not table.isfrozen(source) then
		table.freeze(source)
		if source.inherits then
			table.freeze(source.inherits)
		end
	end
end

--- Whether `name` comes from a source Greed lists, which any plugin may
--- ask for, as opposed to one a plugin or your config added.
function M.listed(name: string): boolean
	return LISTED[name] ~= nil and M.sources[name] == LISTED[name]
end

-- Capture names other editors use, as Greed's (see the highlighting docs).
local NAMES: { [string]: string? } = {
	number = "constant.numeric",
	float = "constant.numeric.float",
	boolean = "constant.builtin.boolean",
	character = "constant.character",
	escape = "constant.character.escape",
	["string.escape"] = "constant.character.escape",
	property = "variable.other.member",
	field = "variable.other.member",
	["variable.member"] = "variable.other.member",
	parameter = "variable.parameter",
	method = "function.method",
	["function.call"] = "function",
	["function.method.call"] = "function.method",
	conditional = "keyword.control.conditional",
	["repeat"] = "keyword.control.repeat",
	include = "keyword.control.import",
	exception = "keyword.control.exception",
	["keyword.conditional"] = "keyword.control.conditional",
	["keyword.repeat"] = "keyword.control.repeat",
	["keyword.return"] = "keyword.control.return",
	["keyword.import"] = "keyword.control.import",
	["keyword.exception"] = "keyword.control.exception",
	module = "namespace",
	delimiter = "punctuation.delimiter",
	["tag.attribute"] = "attribute",
	["type.definition"] = "type",
	["string.special.uri"] = "string.special.url",
	["text.title"] = "markup.heading",
	["text.emphasis"] = "markup.italic",
	["text.strong"] = "markup.bold",
	["text.literal"] = "markup.raw",
	["text.uri"] = "markup.link.url",
	["text.reference"] = "markup.link.text",
}

-- Captures that are only for other editors' own features.
local DROPPED = { embedded = true, spell = true, nospell = true, none = true }

-- A pattern that names any node of a kind, like `(identifier) @variable`.
-- With the first pattern to match some text winning, these go last.
local CATCH_ALL = "^%(([%w_]+)%)%s+@[%w._]+$"

--- `source`, a query written for another editor, with Greed's capture names
--- and its catch-all patterns moved to the end.
function M.adapt(source: string): string
	local renamed = string.gsub(source, "@([%w._]+)", function(name: string): string
		if DROPPED[name] then
			return ""
		end
		return "@" .. (NAMES[name] or name)
	end)
	-- `(pattern/wildcard)`, a node by its supertype, needs the supertypes
	-- in the grammar, which not every build of one has; the node alone
	-- matches the same text.
	renamed = string.gsub(renamed, "%(([%w_]+)/([%w_]+)", "(%2")
	-- Greed doesn't track which names are local variables, so a pattern
	-- for those that aren't is a catch-all, kept after the others.
	renamed =
		string.gsub(renamed, "%(%(([%w_]+)%)%s+(@[%w._]+)%s*%(#is%-not%? local%)%s*%)", "(%1) %2")
	local lines, last = {}, {}
	for line in string.gmatch(renamed .. "\n", "(.-)\n") do
		table.insert(if string.match(line, CATCH_ALL) then last else lines, line)
	end
	for _, line in last do
		table.insert(lines, line)
	end
	return table.concat(lines, "\n")
end

--- How files are fetched: `url` saved at `path`. A `file://` URL, as for a
--- grammar built locally, is copied.
function M.fetch(url: string, path: string)
	local file = string.match(url, "^file://(.+)$")
	if file then
		local copied, err = greed.fs.copy(file, path)
		if not copied then
			error(err, 0)
		end
		return
	end
	local response, err = greed.http.request({ url = url, save = path, timeout = 120000 })
	-- GitHub's downloads redirect to another host, which greed.http leaves
	-- to us; what arrives is checked against its sha256 either way.
	for _ = 1, 5 do
		local location = response and response.headers.location
		if not (response and response.status >= 300 and response.status < 400 and location) then
			break
		end
		response, err = greed.http.request({ url = location, save = path, timeout = 120000 })
	end
	if response == nil then
		error(`downloading {url}: {err}`, 0)
	elseif response.status < 200 or response.status >= 300 then
		error(`downloading {url}: status {response.status}`, 0)
	end
end

local KINDS = { "highlights", "injections" }

-- Where `name`'s files go.
local function folder(name: string, source: Source): string
	local cache = greed.fs.dirs().cache or (greed.fs.cwd() .. "/.greed-cache")
	return `{cache}/grammars/{name}/{source.version}`
end

local function wasm_url(source: Source): string
	if source.url then
		return source.url
	end
	local repo = string.match(source.repo, "/(.+)$") or source.repo
	local file = string.gsub(repo, "-", "_")
	file = string.gsub(file, "^tree_sitter_", "tree-sitter-")
	return `https://github.com/{source.repo}/releases/download/{source.version}/{file}.wasm`
end

local function queries_url(source: Source, kind: string): string
	if source.queries then
		return (string.gsub(source.queries, "{kind}", kind))
	end
	return `https://raw.githubusercontent.com/{source.repo}/{source.version}/queries/{kind}.scm`
end

-- The grammar's files, downloaded if they aren't yet. Returns the
-- WebAssembly file, or nil if it isn't there and can't be downloaded now.
local function files(name: string, source: Source): string?
	local dir = folder(name, source)
	local wasm = `{dir}/grammar.wasm`
	if greed.fs.stat(wasm) then
		return wasm
	end
	if greed.option.get("grammar-download") ~= true then
		return nil
	end
	greed.echo(`downloading the {name} grammar`)
	local part = wasm .. ".part"
	M.fetch(wasm_url(source), part)
	local got = greed.hash.sha256_file(part)
	if got ~= source.sha256 then
		greed.fs.remove(part)
		error(`the {name} grammar downloaded doesn't match its checksum ({got or "unknown"})`, 0)
	end
	for _, kind in KINDS do
		-- Not every grammar has every kind; those that don't are left out.
		pcall(M.fetch, queries_url(source, kind), `{dir}/{kind}.scm`)
	end
	local moved, err = greed.fs.rename(part, wasm)
	if not moved then
		error(err, 0)
	end
	return wasm
end

-- Languages being set up, so a second file opening doesn't start again.
local busy: { [string]: boolean } = {}

--- Sets up the grammar for `name` if Greed knows where to get one:
--- downloads it the first time, loads it and sets its queries, leaving
--- alone any a plugin or your config set from query files (`provided`
--- says which). Returns whether `name` has a grammar now.
function M.ensure(name: string, provided: (language: string, kind: string) -> boolean): boolean
	if table.find(greed.grammars(), name) then
		return true
	end
	local source = M.sources[name]
	if source == nil or busy[name] then
		return false
	end
	busy[name] = true
	local ok, result = pcall(function(): boolean
		local wasm = files(name, source)
		if wasm == nil then
			return false
		end
		greed.syntax.load_grammar(name, wasm, source.symbol)
		local dir = folder(name, source)
		for _, kind in KINDS do
			local own = greed.fs.read(`{dir}/{kind}.scm`)
			if own and not provided(name, kind) then
				local parts = {}
				local parents: { string } = source.inherits or {}
				for _, parent in parents do
					table.insert(parts, greed.syntax.query(parent, kind) or "")
				end
				table.insert(parts, own)
				greed.syntax.set_query(name, kind, M.adapt(table.concat(parts, "\n")))
			end
		end
		return true
	end)
	busy[name] = nil
	if not ok then
		error(result, 0)
	end
	return result
end

return M
