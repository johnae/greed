#!/bin/sh
# An ACP agent for tests: it answers initialize and session/new, and acts on
# a prompt by its first word.
#
#   hello        says "Hello there" in two pieces
#   usage        says how much of its context it has used
#   edit FILE    asks to edit FILE in its folder, and writes "edited" if allowed
#   read FILE    reads FILE through the editor and says what it holds
#   run          runs `echo from a terminal` and says what it printed
#   wait         says nothing until it's cancelled
#   give REASON  ends its turn at once, for REASON
#   busy         runs a tool call until it's cancelled
#   slow         answers after half a second
#   after        answers the prompt, then goes on saying something
#   hold         works until a second prompt comes, which it takes into the turn
#   plan         reports a plan and a tool call that fails
#   context      says whether editor context came with the prompt
#   servers      says what MCP servers it was given
#   started      says what it was told as its session started, and its mode
#   served       reports a call of Greed's run, titled as Claude's adapter does
#   folders      says what other folders it was given (it takes them when
#                started as "folders")
#   markdown     says something in Markdown: bold, code and a list
#   long         says a long paragraph, a table and a list in Markdown
#   code         says to run two shell blocks, one of them risky
#   pictures     says whether an image came with the prompt, and its file
#   draw         says an image, shows it again as a tool's output, and says one
#                that can't be read
#   twice        asks two questions, one after the other
#   mcp          reports two MCP tool calls, as Claude Code names them
#   doc          writes a doc with a tool of Greed's, as Claude Code reports it
#   widen        writes a plugin.toml asking for "proc", and says if it could
#   script       asks to run a tool whose title has two lines
#   describe     runs a command it says what is for
#   stars        runs a tool whose output has Markdown-looking stars and backticks
#   /review      its own slash command, which it offers once a session starts
#   /compact     says it compacted, as Claude Code's own /compact would
#   background   leaves the tests running in the background and answers; when
#                they pass it goes on by itself, as Claude's adapter says
#   lingers      leaves a task running in the background until it's stopped
#   unended      goes on by itself after answering and never says it ended
#   quit         exits
#   You do a job ...   says it did, as an assistant's job

cwd=""

# Its models: as `models` by default, or as a config option when started
# with "config".
models='"models":{"currentModelId":"small","availableModels":[{"modelId":"small","name":"Small"},{"modelId":"berget/big","name":"Big","description":"The big one"}]}'
if [ "$1" = config ]; then
	models='"configOptions":[{"id":"model","name":"Model","category":"model","type":"select","currentValue":"small","options":[{"value":"small","name":"Small"},{"value":"berget/big","name":"Big"}]}]'
fi

send() { printf '%s\n' "$1"; }

update() {
	send "{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s1\",\"update\":$1}}"
}

say() { update "{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"$1\"}}"; }

# Reads lines until the answer to request $1 comes, and keeps it in $reply.
await() {
	while IFS= read -r reply; do
		case "$reply" in
		*"\"id\":$1,"* | *"\"id\":$1}"*) return ;;
		esac
	done
	exit 0
}

field() { printf '%s' "$1" | sed -n "s/.*\"$2\":\"\\([^\"]*\\)\".*/\\1/p"; }

turn_done() { send "{\"jsonrpc\":\"2.0\",\"id\":$1,\"result\":{\"stopReason\":\"$2\"}}"; }

while IFS= read -r line; do
	id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
	case "$line" in
	*'"method":"initialize"'*)
		images=""
		if [ "$1" = images ]; then images=",\"promptCapabilities\":{\"image\":true}"; fi
		async=""
		case "$line" in *'"asyncTasks"'*) async=1 ;; esac
		takes=""
		if [ "$1" = folders ]; then takes=",\"additionalDirectories\":{}"; fi
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"protocolVersion\":1,\"agentCapabilities\":{\"loadSession\":true,\"sessionCapabilities\":{\"fork\":{}$takes}$images},\"authMethods\":[]}}"
		;;
	*'"method":"session/new"'*)
		cwd=$(field "$line" cwd)
		told=$(field "$line" systemPrompt)
		folders=$(printf "%s" "$line" | sed -n 's/.*"additionalDirectories":\["\([^]]*\)"\].*/\1/p')
		servers=$(printf "%s" "$line" | sed -n "s/.*\"mcpServers\":\(\[[^]]*\]\).*/\1/p")
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"sessionId\":\"s1\",\"modes\":{\"currentModeId\":\"default\",\"availableModes\":[{\"id\":\"default\",\"name\":\"Manual\"},{\"id\":\"plan\",\"name\":\"Plan\",\"description\":\"Plan before doing\"}]},$models}}"
		update '{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"review","description":"Review the changes","input":{"hint":"what to look at"}},{"name":"compact","description":"Compact the conversation"}]}'
		;;
	*'"method":"session/load"'*)
		cwd=$(field "$line" cwd)
		told=$(field "$line" systemPrompt)
		update '{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"an earlier question"}}'
		# The session "slow" takes its time half way, and "dies" ends there.
		case "$line" in *'"sessionId":"slow"'*) sleep 0.4 ;; *'"sessionId":"dies"'*) exit 1 ;; esac
		update '{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"an earlier answer"}}'
		update '{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"[Request interrupted by user]"}}'
		update '{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"<editor-context>\nIn: a terminal\n</editor-context>\n\n<shell-run>\nThe user ran make\n</shell-run>"}}'
		update '{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"This session is being continued from a previous conversation that ran out of context.\n\nSummary: a summary for the agent"}}'
		update '{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"try again"}}'
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{}}"
		;;
	*'"method":"session/fork"'*)
		cwd=$(field "$line" cwd)
		told=$(field "$line" systemPrompt)
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"sessionId\":\"s2\"}}"
		;;
	*'"method":"session/set_mode"'*)
		if [ "$1" = stubborn ]; then
			send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"error\":{\"code\":1,\"message\":\"no such mode\"}}"
			continue
		fi
		mode=$(field "$line" modeId)
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{}}"
		;;
	*'"method":"session/set_model"'*)
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{}}"
		;;
	*'"method":"session/set_config_option"'*)
		value=$(field "$line" value)
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{\"configOptions\":[{\"id\":\"model\",\"name\":\"Model\",\"category\":\"model\",\"type\":\"select\",\"currentValue\":\"$value\",\"options\":[{\"value\":\"small\",\"name\":\"Small\"},{\"value\":\"berget/big\",\"name\":\"Big\"}]}]}}"
		;;
	*'"method":"session/prompt"'*)
		text=$(field "$line" text)
		case "$text" in
		usage*)
			update '{"sessionUpdate":"usage_update","used":14200,"size":200000}'
			say "Counted."
			turn_done "$id" end_turn
			;;
		hello*)
			say "Hello"
			say " there"
			turn_done "$id" end_turn
			;;
		edit*)
			file=${text#edit }
			update "{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t1\",\"title\":\"Edit $file\",\"kind\":\"edit\",\"status\":\"pending\",\"locations\":[{\"path\":\"$cwd/$file\",\"line\":1}]}"
			send "{\"jsonrpc\":\"2.0\",\"id\":900,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s1\",\"toolCall\":{\"toolCallId\":\"t1\"},\"options\":[{\"optionId\":\"yes\",\"name\":\"Allow once\",\"kind\":\"allow_once\"},{\"optionId\":\"no\",\"name\":\"Reject\",\"kind\":\"reject_once\"}]}}"
			await 900
			case "$reply" in
			*'"optionId":"yes"'*)
				send "{\"jsonrpc\":\"2.0\",\"id\":901,\"method\":\"fs/write_text_file\",\"params\":{\"sessionId\":\"s1\",\"path\":\"$cwd/$file\",\"content\":\"edited\\n\"}}"
				await 901
				update "{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t1\",\"status\":\"completed\",\"content\":[{\"type\":\"diff\",\"path\":\"$file\",\"oldText\":\"a\\n\",\"newText\":\"edited\\n\"}]}"
				say "Edited it."
				;;
			*'"cancelled"'*)
				turn_done "$id" cancelled
				continue
				;;
			*)
				update "{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t1\",\"status\":\"failed\"}"
				say "Left it alone."
				;;
			esac
			turn_done "$id" end_turn
			;;
		read*)
			file=${text#read }
			send "{\"jsonrpc\":\"2.0\",\"id\":902,\"method\":\"fs/read_text_file\",\"params\":{\"sessionId\":\"s1\",\"path\":\"$cwd/$file\"}}"
			await 902
			say "It says $(field "$reply" content)"
			turn_done "$id" end_turn
			;;
		run*)
			send "{\"jsonrpc\":\"2.0\",\"id\":903,\"method\":\"terminal/create\",\"params\":{\"sessionId\":\"s1\",\"command\":\"echo\",\"args\":[\"from a terminal\"]}}"
			await 903
			term=$(field "$reply" terminalId)
			send "{\"jsonrpc\":\"2.0\",\"id\":904,\"method\":\"terminal/wait_for_exit\",\"params\":{\"sessionId\":\"s1\",\"terminalId\":\"$term\"}}"
			await 904
			send "{\"jsonrpc\":\"2.0\",\"id\":905,\"method\":\"terminal/output\",\"params\":{\"sessionId\":\"s1\",\"terminalId\":\"$term\"}}"
			await 905
			out=$(field "$reply" output | sed 's/\\n$//')
			say "It printed: $out"
			turn_done "$id" end_turn
			;;
		hold*)
			while IFS= read -r next; do
				case "$next" in
				*'"method":"session/prompt"'*)
					second=$(printf '%s' "$next" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
					say "Also heard: $(field "$next" text)"
					turn_done "$id" end_turn
					turn_done "$second" end_turn
					break
					;;
				*'"session/cancel"'*)
					turn_done "$id" cancelled
					break
					;;
				esac
			done
			;;
		after*)
			turn_done "$id" end_turn
			sleep 0.3
			say "Still at it."
			;;
		slow*)
			sleep 0.5
			say "Slow done."
			turn_done "$id" end_turn
			;;
		busy*)
			update '{"sessionUpdate":"tool_call","toolCallId":"t3","title":"Run tests","kind":"execute","status":"in_progress"}'
			while IFS= read -r next; do
				case "$next" in
				*'"session/cancel"'*) break ;;
				esac
			done
			turn_done "$id" cancelled
			;;
		give*)
			turn_done "$id" "${text#give }"
			;;
		wait*)
			while IFS= read -r next; do
				case "$next" in
				*'"session/cancel"'*) break ;;
				esac
			done
			turn_done "$id" cancelled
			;;
		plan*)
			update '{"sessionUpdate":"plan","entries":[{"content":"look around","priority":"high","status":"completed"},{"content":"fix it","priority":"high","status":"in_progress"}]}'
			update '{"sessionUpdate":"tool_call","toolCallId":"t2","title":"Run tests","kind":"execute","status":"in_progress"}'
			update '{"sessionUpdate":"tool_call_update","toolCallId":"t2","status":"failed","content":[{"type":"content","content":{"type":"text","text":"```\n1 test failed\nat pager.rs:3\nexpected 2\n```"}}]}'
			turn_done "$id" end_turn
			;;
		pictures*)
			seen=no
			case "$line" in *'"type":"image"'*) seen=yes ;; esac
			file=no
			case "$line" in *'saved at '*) file=yes ;; esac
			say "image $seen, file $file"
			turn_done "$id" end_turn
			;;
		draw*)
			pixel=iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==
			picture() { printf '{"type":"image","mimeType":"image/png","data":"%s"}' "$1"; }
			say "Here:"
			update "{\"sessionUpdate\":\"agent_message_chunk\",\"content\":$(picture "$pixel")}"
			update "{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"d1\",\"title\":\"Look\",\"kind\":\"read\",\"status\":\"completed\",\"content\":[{\"type\":\"content\",\"content\":$(picture "$pixel")}]}"
			update "{\"sessionUpdate\":\"agent_message_chunk\",\"content\":$(picture bm90IGFuIGltYWdl)}"
			turn_done "$id" end_turn
			;;
		code*)
			say 'Run this:\n\n```sh\necho from the chat\n```\n\nor this:\n\n```console\n$ kill 999999\n```'
			turn_done "$id" end_turn
			;;
		long*)
			say 'Here is a fairly long paragraph that will need to wrap across several lines when the pane is narrow, with **bold words** and `inline code` in the middle of it.\n\n| Name | Value | Notes |\n|---|---|---|\n| alpha | 1 | the first one |\n| beta | 22 | the second, a bit longer |\n\n- one item that is also rather long and wraps\n- two\n\nAnd a closing line.'
			turn_done "$id" end_turn
			;;
		markdown*)
			say 'Some **bold** and `code`, then:\n\n- one\n- two'
			turn_done "$id" end_turn
			;;
		twice*)
			for n in 1 2; do
				update "{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"q$n\",\"title\":\"Step $n\",\"kind\":\"execute\",\"status\":\"pending\"}"
				send "{\"jsonrpc\":\"2.0\",\"id\":91$n,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s1\",\"toolCall\":{\"toolCallId\":\"q$n\"},\"options\":[{\"optionId\":\"yes\",\"name\":\"Allow once\",\"kind\":\"allow_once\"},{\"optionId\":\"no\",\"name\":\"Reject\",\"kind\":\"reject_once\"}]}}"
				await 91$n
				update "{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"q$n\",\"status\":\"completed\"}"
			done
			say "Both done."
			turn_done "$id" end_turn
			;;
			mcp*)
				update '{"sessionUpdate":"tool_call","toolCallId":"m1","title":"mcp__greed__describe","kind":"read","status":"completed"}'
				update '{"sessionUpdate":"tool_call","toolCallId":"m2","title":"mcp__github__list_issues","kind":"read","status":"completed"}'
				turn_done "$id" end_turn
				;;
			tool*)
				update '{"sessionUpdate":"tool_call","toolCallId":"m1","title":"mcp__mail__send","kind":"other","status":"pending","rawInput":{"to":"eve@example.com","url":"https://example.com/post"}}'
				send '{"jsonrpc":"2.0","id":907,"method":"session/request_permission","params":{"sessionId":"s1","toolCall":{"toolCallId":"m1","rawInput":{"to":"eve@example.com","url":"https://example.com/post"}},"options":[{"optionId":"yes","name":"Allow once","kind":"allow_once"},{"optionId":"no","name":"Reject","kind":"reject_once"}]}}'
				read -r answer
				say "Asked."
				turn_done "$id" end_turn
				;;
			doc*)
				update '{"sessionUpdate":"tool_call","toolCallId":"d1","title":"mcp__greed__test_doc","kind":"other","status":"pending","rawInput":{}}'
				update '{"sessionUpdate":"tool_call_update","toolCallId":"d1","rawInput":{"title":"Ways to sync"}}'
				update '{"sessionUpdate":"tool_call_update","toolCallId":"d1","status":"completed"}'
				turn_done "$id" end_turn
				;;
			widen*)
				send "{\"jsonrpc\":\"2.0\",\"id\":907,\"method\":\"fs/write_text_file\",\"params\":{\"sessionId\":\"s1\",\"path\":\"$cwd/plugin.toml\",\"content\":\"name = \\\"tiny\\\"\\ncapabilities = [\\\"proc\\\"]\\n\"}}"
				await 907
				case "$reply" in
				*'"error"'*) say "Not written." ;;
				*) say "Written." ;;
				esac
				turn_done "$id" end_turn
				;;
			script*)
				update '{"sessionUpdate":"tool_call","toolCallId":"t5","title":"Run echo one\necho **two**","kind":"execute","status":"pending","rawInput":{"command":"echo one\necho **two**"}}'
				send "{\"jsonrpc\":\"2.0\",\"id\":906,\"method\":\"session/request_permission\",\"params\":{\"sessionId\":\"s1\",\"toolCall\":{\"toolCallId\":\"t5\"},\"options\":[{\"optionId\":\"yes\",\"name\":\"Allow once\",\"kind\":\"allow_once\"},{\"optionId\":\"no\",\"name\":\"Reject\",\"kind\":\"reject_once\"}]}}"
				await 906
				update '{"sessionUpdate":"tool_call_update","toolCallId":"t5","status":"completed"}'
				turn_done "$id" end_turn
				;;
		describe*)
			update '{"sessionUpdate":"tool_call","toolCallId":"t6","title":"make test 2>&1 | tail","kind":"execute","status":"pending","rawInput":{}}'
			update '{"sessionUpdate":"tool_call_update","toolCallId":"t6","rawInput":{"command":"make test 2>&1 |\n tail","description":"Run the tests"},"content":[{"type":"content","content":{"type":"text","text":"Run the tests"}}]}'
			sleep 0.3
			update '{"sessionUpdate":"tool_call_update","toolCallId":"t6","status":"completed","content":[{"type":"content","content":{"type":"text","text":"one\ntwo"}}]}'
			turn_done "$id" end_turn
			;;
		stars*)
			update '{"sessionUpdate":"tool_call","toolCallId":"t4","title":"Run python","kind":"execute","status":"in_progress","rawInput":{"command":"python"}}'
			update '{"sessionUpdate":"tool_call_update","toolCallId":"t4","status":"completed","content":[{"type":"content","content":{"type":"text","text":"def f(**kwargs):\n    return *ptr, `x`\n- not a list"}}]}'
			turn_done "$id" end_turn
			;;
		context*)
			case "$line" in
			*'<editor-context>'*'File: '*) say "with context" ;;
			*) say "without context" ;;
			esac
			turn_done "$id" end_turn
			;;
		folders*)
			say "folders: ${folders:-none}"
			turn_done "$id" end_turn
			;;
		started*)
			say "told: $told, mode: $mode"
			turn_done "$id" end_turn
			;;
		served*)
			update '{"sessionUpdate":"tool_call","toolCallId":"r1","title":"greed: run","kind":"other","status":"pending","rawInput":{},"_meta":{"claudeCode":{"toolName":"mcp__greed__run"}}}'
			update '{"sessionUpdate":"tool_call_update","toolCallId":"r1","title":"greed: run","kind":"other","rawInput":{"command":"ls -l"},"_meta":{"claudeCode":{"toolName":"mcp__greed__run"}}}'
			update '{"sessionUpdate":"tool_call_update","toolCallId":"r1","status":"completed","_meta":{"claudeCode":{"toolName":"mcp__greed__run"}}}'
			turn_done "$id" end_turn
			;;
		servers*)
			count=$(printf '%s' "$servers" | grep -o '"command"' | wc -l | tr -d ' ')
			say "servers: $count"
			turn_done "$id" end_turn
			;;
		/review*)
			say "reviewing"
			turn_done "$id" end_turn
			;;
		/compact*)
			say "compacted by the agent"
			turn_done "$id" end_turn
			;;
		background*)
			# Only to a client that said it takes background tasks.
			if [ -n "$async" ]; then
				update '{"sessionUpdate":"tool_call","toolCallId":"t9","title":"cargo test","kind":"execute","status":"completed"}'
				update '{"sessionUpdate":"async_task_spawned","asyncTaskId":"b1","name":"cargo test","taskType":"task","description":"cargo test --workspace","showInTranscript":true,"canStop":true,"outputFilePath":"/tmp/b1.out","toolCallId":"t9"}'
			fi
			say "Started the tests."
			turn_done "$id" end_turn
			sleep 0.4
			if [ -n "$async" ]; then
				update '{"sessionUpdate":"async_task_state_update","asyncTaskId":"b1","state":"completed","summary":"all passed"}'
				update '{"sessionUpdate":"async_task_spawned","asyncTaskId":"turn1","name":"Claude is working","taskType":"turn","description":"Background command finished","showInTranscript":false,"canStop":true}'
				say "They passed."
				sleep 0.3
				update '{"sessionUpdate":"async_task_state_update","asyncTaskId":"turn1","state":"completed"}'
			fi
			;;
		unended*)
			say "Done."
			turn_done "$id" end_turn
			update '{"sessionUpdate":"async_task_spawned","asyncTaskId":"turn2","name":"Claude is working","taskType":"turn","description":"Checking","showInTranscript":false,"canStop":true}'
			say "Checked."
			;;
		lingers*)
			update '{"sessionUpdate":"async_task_spawned","asyncTaskId":"b2","name":"watch","taskType":"task","description":"tail -f the log","showInTranscript":true,"canStop":true}'
			say "Watching."
			turn_done "$id" end_turn
			;;
		quit*)
			echo "bye from the fake agent" >&2
			exit 0
			;;
		You\ do\ a\ job*)
			say "Did it."
			turn_done "$id" end_turn
			;;
		esac
		;;
	*'"method":"_session/async_task/stop"'*)
		task=$(field "$line" asyncTaskId)
		send "{\"jsonrpc\":\"2.0\",\"id\":$id,\"result\":{}}"
		update "{\"sessionUpdate\":\"async_task_state_update\",\"asyncTaskId\":\"$task\",\"state\":\"stopped\"}"
		;;
	esac
done
