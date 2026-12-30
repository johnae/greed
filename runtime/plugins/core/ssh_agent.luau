-- Asking before a program uses your ssh keys. A session reaches the ssh
-- agent of each machine you attached from with `greed ssh`; before a
-- program there signs with one of its keys, you're asked on that client and
-- wherever else you answer questions (questions.luau), as
-- `ssh-agent-confirm` says, or `ssh-agent-confirm-hosts` for this machine:
-- never, the first time since the client attached, or every time.

local greed = require("@greed")
local questions = require("./questions")

greed.option.define({
	name = "ssh-agent-confirm",
	needs = "ssh-agent",
	default = "first",
	choices = { "never", "first", "always" },
	doc = "When to ask before a program signs with an ssh key forwarded by greed ssh: never, first (once each time you attach) or always",
})

greed.option.define({
	name = "ssh-agent-confirm-hosts",
	needs = "ssh-agent",
	default = "",
	doc = 'ssh-agent-confirm for some machines alone, by the name of the machine the session runs on: "bastion=always devbox=never"',
})

greed.option.define({
	name = "ssh-agent-confirm-anywhere",
	needs = "ssh-agent",
	default = true,
	doc = "Whether you may allow the use of a forwarded ssh key from your phone and your other sessions too, or only in the session where it's asked",
})

-- When to ask on this machine: its entry in ssh-agent-confirm-hosts, or
-- ssh-agent-confirm.
local function confirm_here(): string
	local here = greed.hostname()
	local hosts = greed.option.get("ssh-agent-confirm-hosts") :: string
	for host, how in string.gmatch(hosts, "([^%s=]+)=(%S+)") do
		if host == here and (how == "never" or how == "first" or how == "always") then
			return how
		end
	end
	return greed.option.get("ssh-agent-confirm") :: string
end

-- The clients you allowed since they attached, for "first".
local allowed: { [number]: boolean } = {}

-- A question open about a client's keys, and the requests that wait for
-- its answer.
type Use = { asked: questions.Asked, ids: { number } }
local uses: { Use } = {}
-- For "first", each client's: its answer goes for every request meanwhile.
local shared: { [number]: Use } = {}

-- What to ask about `event`, a yes to which holds `until_detach`.
local function question(event: greed.SshAgentUse, until_detach: boolean): questions.Question
	local here = greed.hostname() or "the other machine"
	local host = event.host
	local key = if event.key then ` "{event.key}"` else ""
	local where = if host then ` on {host}` else ""
	local whose = if host then `{host} has` else "you forward"
	local holds = if host then `until {host} detaches` else "until you detach"
	return {
		title = `A program on {here} asks to sign with your ssh key{key}{where}`,
		why = if until_detach
			then `Allowing it goes for every key {whose}, {holds}.`
			else "Allowing it goes for this once.",
		notice = "Your ssh key is asked for",
		choices = {
			{ key = "y", name = if until_detach then `Allow {holds}` else "Allow once" },
			{ key = "n", name = "Refuse", refuses = true },
		},
		only_here = greed.option.get("ssh-agent-confirm-anywhere") ~= true,
	}
end

greed.on("ssh_agent.use", function(event: greed.SshAgentUse)
	local confirm = confirm_here()
	local first = confirm == "first"
	if confirm == "never" or (first and allowed[event.client]) then
		greed.ssh_agent.answer(event.id, true)
		return
	end
	local together = if first then shared[event.client] else nil
	if together then
		table.insert(together.ids, event.id)
		return
	end
	local use: Use = { asked = questions.open(question(event, first)), ids = { event.id } }
	table.insert(uses, use)
	if first then
		shared[event.client] = use
	end
	local answer = use.asked.wait()
	table.remove(uses, table.find(uses, use))
	if shared[event.client] == use then
		shared[event.client] = nil
	end
	local yes = answer == 1
	if yes and first then
		allowed[event.client] = true
	elseif answer and not yes then
		greed.echo("refused the ssh key")
	end
	for _, id in use.ids do
		greed.ssh_agent.answer(id, yes)
	end
end)

-- A program that gave up, or whose client went, needs no answer.
greed.on("ssh_agent.over", function(event: greed.SshAgentOver)
	for _, use in uses do
		local at = table.find(use.ids, event.id)
		if at then
			table.remove(use.ids, at)
			if #use.ids == 0 then
				use.asked.withdraw()
			end
			return
		end
	end
end)

greed.on("client.detached", function(event: greed.ClientDetached)
	allowed[event.client] = nil
end)

return {}
