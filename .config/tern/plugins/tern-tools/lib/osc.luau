-- 带内 OSC 2 信号通道：接收本机或远端主机 Neovim 发来的浮窗小终端指令
--
-- 协议（通过 OSC 2 窗口标题穿透 QUIC 远程会话，发送端紧跟恢复标题防闪烁）
--   __tern_tools:<seq>:popup_toggle[:<base64_cwd>]
--   __tern_tools:<seq>:popup_open_at:<base64_cwd>

local popup = require("./popup")

local M = {}

local PREFIX = "__tern_tools:"
local last_seq_by_pane: { [number]: string } = {}

local function decode_cwd(encoded: string?): string?
	if not encoded or encoded == "" then
		return nil
	end
	local ok, decoded = pcall(tern.base64.decode, encoded)
	if not ok or type(decoded) ~= "string" then
		return nil
	end
	local trimmed = (decoded:gsub("^%s+", ""):gsub("%s+$", ""))
	return trimmed ~= "" and trimmed or nil
end

function M.on_title(ev: any, cx: any): ()
	if not ev or not cx or type(ev.title) ~= "string" or type(ev.pane) ~= "number" then
		return
	end
	if string.sub(ev.title, 1, #PREFIX) ~= PREFIX then
		return
	end
	-- 安全边界：仅响应当前聚焦窗格发出的带内指令，忽略后台窗格日志输出
	if cx.session:focused() ~= ev.pane then
		return
	end

	local body = string.sub(ev.title, #PREFIX + 1)
	local seq, op, rest = string.match(body, "^(%d+):([%w_]+):?(.*)$")
	if not seq or not op then
		return
	end
	if last_seq_by_pane[ev.pane] == seq then
		return
	end
	last_seq_by_pane[ev.pane] = seq

	if op == "popup_toggle" then
		popup.toggle(cx, decode_cwd(rest))
	elseif op == "popup_open_at" then
		popup.open_at(cx, decode_cwd(rest))
	end
end

function M.on_pane_closed(pane_id: number): ()
	last_seq_by_pane[pane_id] = nil
end

return M
