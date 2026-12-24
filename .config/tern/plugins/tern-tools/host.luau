-- tern-tools 主机半边：为远端客户端窗口提供就地 scrollback 抓取与临时文件兜底清理
--
-- 当远端主机（如 Mac / Linux）也安装本插件时，客户端窗口按 Ctrl+q v 通过 `cx.hosts:send()`
-- 委托本机抓取当前窗格历史并写入本机临时文件，再由客户端在同一窗格上拉起本机 Neovim 浏览

local capture = require("./lib/capture")

local function is_owned_temp_file(path: string): boolean
	local prefix = tern.plugin.data .. "/scrollback-"
	if string.sub(path, 1, #prefix) ~= prefix then
		return false
	end
	return string.find(path, "..", 1, true) == nil
end

tern.on("message", function(ev, _cx)
	local data = ev.data
	if type(data) ~= "table" then
		return { ok = false, error = "invalid payload" }
	end

	local win_key = type(ev.window) == "string" and ev.window or nil

	if data.op == "capture_scrollback" then
		local script_path = tern.plugin.dir .. "/nvim/scrollback.lua"
		if not tern.fs.exists(script_path) then
			return { ok = false, error = "nvim/scrollback.lua not found on remote host" }
		end

		-- 客户端 window.luau 的远端 pane ID 带 host tag 打包，不能直接传给宿主 CLI；默认用 @focused + --window
		local target = (type(data.pane) == "string" and data.pane ~= "") and data.pane or "@focused"
		local kind = type(data.kind) == "string" and data.kind or "terminal"
		local cmds = type(data.cmds) == "table" and data.cmds or nil
		local ok = pcall(capture.capture_pane, nil, target, kind, win_key, function(text)
			if not text then
				ev:reply({ ok = false, capture_failed = true, error = "failed to capture scrollback on remote host" })
				return
			end
			local tmp_file, write_err = capture.write_temp_scrollback(target, text, cmds)
			if not tmp_file then
				ev:reply({ ok = false, error = write_err or "failed to write temp file on remote host" })
				return
			end
			ev:reply({
				ok = true,
				tmp_file = tmp_file,
				script_path = script_path,
			})
		end)
		if not ok then
			return { ok = false, capture_failed = true, error = "capture invocation failed" }
		end
		return nil
	end

	if data.op == "write_scrollback" and type(data.text) == "string" then
		local script_path = tern.plugin.dir .. "/nvim/scrollback.lua"
		if not tern.fs.exists(script_path) then
			return { ok = false, error = "nvim/scrollback.lua not found on remote host" }
		end
		local target = (type(data.pane) == "string" and data.pane ~= "") and data.pane or "remote"
		local cmds = type(data.cmds) == "table" and data.cmds or nil
		local tmp_file, write_err = capture.write_temp_scrollback(target, data.text, cmds)
		if not tmp_file then
			return { ok = false, error = write_err or "failed to write temp file on remote host" }
		end
		return {
			ok = true,
			tmp_file = tmp_file,
			script_path = script_path,
		}
	end

	if data.op == "cleanup_temp" and type(data.path) == "string" then
		if is_owned_temp_file(data.path) then
			capture.cleanup_temp(data.path)
		end
		return { ok = true }
	end

	return { ok = false, error = "unknown op" }
end)
