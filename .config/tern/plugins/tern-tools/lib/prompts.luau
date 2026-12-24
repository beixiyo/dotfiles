-- 按窗格记录近期执行过的命令首行（经 `command_started` 事件，覆盖本机与远端主机）：
-- Tern 原生提示符把 PS1 置为空白占位、`tern capture` 不导出提示符图标，
-- 借助命令序列可在 Neovim scrollback 视图中精确还原每个命令起点供 `[` / `]` 跳转

local M = {}

local MAX_COMMANDS_PER_PANE = 200
local cmds_by_pane: { [number]: { string } } = {}

local function normalize_first_line(raw: any): string?
	if type(raw) ~= "string" then
		return nil
	end
	local first = raw:match("^([^\r\n]+)")
	if not first then
		return nil
	end
	local trimmed = first:gsub("^%s+", ""):gsub("%s+$", "")
	if trimmed == "" then
		return nil
	end
	return trimmed
end

function M.on_command_started(ev: any): ()
	if not ev or type(ev.pane) ~= "number" then
		return
	end
	local line = normalize_first_line(ev.line)
	if not line then
		return
	end

	local list = cmds_by_pane[ev.pane]
	if not list then
		list = {}
		cmds_by_pane[ev.pane] = list
	end
	table.insert(list, line)
	if #list > MAX_COMMANDS_PER_PANE then
		table.remove(list, 1)
	end
end

function M.list(pane_id: number, pane_info: any): { string }
	local out: { string } = {}
	local recorded = cmds_by_pane[pane_id]
	if recorded and #recorded > 0 then
		for _, line in ipairs(recorded) do
			table.insert(out, line)
		end
		return out
	end

	-- 插件刚重载、尚未收到本窗格新事件时，用 PaneInfo 里的最近一条命令兜底
	if type(pane_info) == "table" then
		local last_line = pane_info.last and normalize_first_line(pane_info.last.line) or nil
		if last_line then
			table.insert(out, last_line)
		end
		local running_line = pane_info.running and normalize_first_line(pane_info.running.line) or nil
		if running_line and running_line ~= last_line then
			table.insert(out, running_line)
		end
	end
	return out
end

function M.on_pane_closed(pane_id: number): ()
	cmds_by_pane[pane_id] = nil
end

function M.reset(): ()
	cmds_by_pane = {}
end

return M
