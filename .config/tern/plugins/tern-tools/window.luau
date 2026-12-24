-- Tern 工作流增强插件入口：仅负责命令注册与窗口事件分发

local osc = require("./lib/osc")
local popup = require("./lib/popup")
local prompts = require("./lib/prompts")
local scrollback = require("./lib/scrollback")

tern.command({
	id = "scrollback_nvim",
	title = "Scrollback in Neovim",
	description = "Capture focused pane scrollback (with ANSI colors) and browse it in Neovim.",
	group = "tern-tools",
	keys = { "ctrl+q>v" },
	run = scrollback.open,
})

tern.command({
	id = "popup_toggle",
	title = "Toggle Floating Popup Terminal",
	description = "Show or park a persistent floating terminal over the focused pane.",
	group = "tern-tools",
	keys = { "ctrl+`" },
	run = popup.toggle,
})

tern.on("title", function(ev, cx)
	osc.on_title(ev, cx)
end)

tern.on("command_started", function(ev)
	prompts.on_command_started(ev)
end)

tern.on("pane_closed", function(ev, cx)
	local closed = ev and ev.pane or nil
	if not closed then
		return
	end
	osc.on_pane_closed(closed)
	prompts.on_pane_closed(closed)
	scrollback.on_pane_closed(closed, cx)
	popup.on_pane_closed(closed, cx)
end)

tern.on("unload", function()
	prompts.reset()
	scrollback.reset()
end)
