-- Neovim Scrollback 视图管理（Ctrl+q v）
-- 本机与远端主机统一支持：本机直接抓取，远端通过 `cx.hosts:send()` 委托远端 host.luau 就地抓取，
-- 然后在目标主机拉起完整 Neovim 只读打开，处理防套娃、防并发、临时文件兜底删除与关闭后焦点还原

local capture = require("./capture")
local prompts = require("./prompts")
local util = require("./util")

local M = {}

local VIEWER_FLOAT_SIZE = { 0.9, 0.9 }
local REMOTE_CAPTURE_TIMEOUT_MS = 4000

type ViewerMeta = {
	tmp_file: string,
	return_to: number,
	is_remote: boolean,
}

local viewer_meta: { [number]: ViewerMeta } = {}
local capturing = false

local function launch_viewer(
	cx: any,
	focused: number,
	float_owner: number,
	tmp_file: string,
	script_path: string,
	is_remote: boolean
): ()
	if not cx.session:pane(float_owner) then
		if not is_remote then
			capture.cleanup_temp(tmp_file)
		elseif cx.hosts then
			pcall(function()
				cx.hosts:send(nil, { op = "cleanup_temp", path = tmp_file }, { timeout_ms = 1000 })
			end)
		end
		return
	end

	-- cwd 设为 `/`（命中 auto-session suppressed_dirs），避免误恢复/覆盖项目会话；
	-- `-i NONE` 不污染 shada；正常加载用户完整 init.lua（含 flash.nvim 等插件）
	local expand_flag = is_remote and "0" or "1"
	local cmd = "TERN_SCROLLBACK_FILE="
		.. util.shell_quote(tmp_file)
		.. " TERN_SCROLLBACK_EXPAND="
		.. expand_flag
		.. " exec nvim -i NONE -c "
		.. util.shell_quote("luafile " .. script_path)

	local viewer = cx.layout:split(float_owner, "right", { cwd = "/", command = cmd })
	if not viewer then
		if not is_remote then
			capture.cleanup_temp(tmp_file)
		elseif cx.hosts then
			pcall(function()
				cx.hosts:send(nil, { op = "cleanup_temp", path = tmp_file }, { timeout_ms = 1000 })
			end)
		end
		cx:toast("error", "Scrollback", "Failed to open Neovim viewer")
		return
	end

	viewer_meta[viewer] = {
		tmp_file = tmp_file,
		return_to = focused,
		is_remote = is_remote,
	}

	cx.layout:float(viewer, float_owner, "br", { focus = true, size = VIEWER_FLOAT_SIZE })
	cx.layout:focus(viewer)
end

function M.open(cx: any): ()
	if capturing then
		return
	end

	local focused = cx.session:focused()
	if not focused or viewer_meta[focused] then
		return
	end

	local pane = cx.session:pane(focused)
	if not pane or (pane.kind ~= "terminal" and pane.kind ~= "agent") then
		cx:toast("info", "Scrollback", "Focus a terminal or agent pane first")
		return
	end

	local float_owner = util.resolve_tiled_owner(cx, focused)
	local cmds = prompts.list(focused, pane)

	-- 远端主机窗格：window 侧 focused 带 host tag 打包，不能原样传给远端 CLI；传 @focused 由 host.luau 配合 ev.window 解析
	local host = cx.hosts and cx.hosts:current() or nil
	if host and host.kind == "remote" then
		capturing = true
		local ok_send, awaitable = pcall(function()
			return cx.hosts:send(nil, {
				op = "capture_scrollback",
				pane = "@focused",
				kind = pane.kind,
				cmds = cmds,
			}, { timeout_ms = REMOTE_CAPTURE_TIMEOUT_MS })
		end)

		if not ok_send or not awaitable or type(awaitable.next) ~= "function" then
			capturing = false
			cx:toast("info", "Scrollback", "Install tern-tools on the remote host to use Ctrl+q v remotely")
			return
		end

		awaitable:next(function(answer, err, next_cx)
			if not next_cx then
				capturing = false
				return
			end
			if not err and type(answer) == "table" and answer.ok == true and type(answer.tmp_file) == "string" and type(answer.script_path) == "string" then
				capturing = false
				launch_viewer(next_cx, focused, float_owner, answer.tmp_file, answer.script_path, true)
				return
			end

			-- 远端 `tern capture` 失败时（如远端 daemon PATH 无 tern CLI），回退到客户端内存可读纯文本写入远端
			if not err and type(answer) == "table" and answer.capture_failed == true and next_cx.hosts then
				local fallback_text = capture.read_text_fallback(next_cx, focused)
				if fallback_text then
					local ok_write, write_await = pcall(function()
						return next_cx.hosts:send(nil, {
							op = "write_scrollback",
							pane = "remote",
							text = fallback_text,
							cmds = cmds,
						}, { timeout_ms = REMOTE_CAPTURE_TIMEOUT_MS })
					end)
					if ok_write and write_await and type(write_await.next) == "function" then
						write_await:next(function(w_ans, w_err, w_cx)
							capturing = false
							if not w_cx then
								return
							end
							if not w_err and type(w_ans) == "table" and w_ans.ok == true and type(w_ans.tmp_file) == "string" and type(w_ans.script_path) == "string" then
								launch_viewer(w_cx, focused, float_owner, w_ans.tmp_file, w_ans.script_path, true)
								return
							end
							local reason = type(w_ans) == "table" and w_ans.error or w_err or "failed to write remote scrollback"
							w_cx:toast("error", "Scrollback (Remote)", tostring(reason))
						end)
						return
					end
				end
			end

			capturing = false
			local reason = type(answer) == "table" and answer.error or err or "remote host plugin unavailable"
			next_cx:toast("error", "Scrollback (Remote)", tostring(reason))
		end)
		return
	end

	-- 本机窗格
	if tern.runtime.os == "ios" then
		return
	end

	local script_path = tern.plugin.dir .. "/nvim/scrollback.lua"
	if not tern.fs.exists(script_path) then
		cx:toast("error", "Scrollback", "nvim/scrollback.lua not found")
		return
	end

	capturing = true
	local ok_cap = pcall(capture.capture_pane, cx, focused, pane.kind, nil, function(text, next_cx)
		capturing = false
		if not next_cx then
			return
		end
		if not text then
			next_cx:toast("error", "Scrollback", "Failed to capture scrollback")
			return
		end
		local tmp_file, write_err = capture.write_temp_scrollback(focused, text, cmds)
		if not tmp_file then
			next_cx:toast("error", "Scrollback", write_err or "Failed to write temp scrollback")
			return
		end
		launch_viewer(next_cx, focused, float_owner, tmp_file, script_path, false)
	end)

	if not ok_cap then
		capturing = false
	end
end

function M.on_pane_closed(pane_id: number, cx: any): ()
	local meta = viewer_meta[pane_id]
	if not meta then
		return
	end
	viewer_meta[pane_id] = nil

	-- Neovim 正常启动时已读完即删，这里兜底清理启动失败/早退残留
	if meta.is_remote then
		if cx and cx.hosts then
			pcall(function()
				cx.hosts:send(nil, { op = "cleanup_temp", path = meta.tmp_file }, { timeout_ms = 1000 })
			end)
		end
	else
		capture.cleanup_temp(meta.tmp_file)
	end

	if cx and meta.return_to and cx.session:pane(meta.return_to) then
		pcall(function()
			cx.layout:focus(meta.return_to)
		end)
	end
end

function M.reset(): ()
	capturing = false
end

return M
