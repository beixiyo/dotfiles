-- 窗格历史抓取（window.luau 与 host.luau 共享）
-- 优先 `tern capture --scrollback`（终端保留 ANSI 色彩，Agent 抓 surface 文本）
-- 窗口上下文无守护进程时（如无头测试）回退 `cx.session:read`

local util = require("./util")

local M = {}

local CAPTURE_TIMEOUT_MS = 3000

local function to_pane_str(pane_id: number | string): string
	return type(pane_id) == "string" and pane_id or util.format_id(pane_id)
end

function M.read_text_fallback(cx: any, pane_id: number | string): string?
	if not cx or type(pane_id) ~= "number" then
		return nil
	end
	local ok, text = pcall(function()
		return cx.session:read(pane_id, {
			as = "text",
			lines = 2000,
			scrollback = true,
			max_chars = 64000,
		})
	end)
	if ok and type(text) == "string" then
		return text
	end
	return nil
end

function M.capture_pane(
	cx: any,
	pane_id: number | string,
	pane_kind: string,
	window_key: string?,
	cb: (text: string?, next_cx: any) -> ()
): ()
	local argv = { "tern", "capture", to_pane_str(pane_id), "--scrollback" }
	if pane_kind == "terminal" then
		table.insert(argv, "--ansi")
	else
		table.insert(argv, "--surfaces")
	end
	if type(window_key) == "string" then
		table.insert(argv, "--window")
		table.insert(argv, window_key)
	end

	local ok = pcall(tern.process.run, argv, { timeout_ms = CAPTURE_TIMEOUT_MS }, function(res, next_cx)
		if res.status == 0 then
			cb(res.stdout or "", next_cx)
		elseif next_cx then
			cb(M.read_text_fallback(next_cx, pane_id), next_cx)
		else
			cb(nil, nil)
		end
	end)
	if not ok then
		cb(M.read_text_fallback(cx, pane_id), cx)
	end
end

function M.write_temp_scrollback(pane_id: number | string, text: string, cmds: { string }?): (string?, string?)
	util.ensure_data_dir()
	local safe_id = (to_pane_str(pane_id):gsub("[^%w_-]", ""))
	if safe_id == "" then
		safe_id = "pane"
	end
	local path = tern.plugin.data
		.. "/scrollback-"
		.. safe_id
		.. "-"
		.. util.format_id(math.floor(tern.now()))
		.. ".ansi"
	local ok, err = pcall(tern.fs.write, path, text)
	if not ok then
		return nil, tostring(err)
	end

	if type(cmds) == "table" and #cmds > 0 then
		local lines: { string } = {}
		for _, item in ipairs(cmds) do
			if type(item) == "string" and item ~= "" then
				table.insert(lines, (item:gsub("[\r\n]+", " ")))
			end
		end
		if #lines > 0 then
			pcall(tern.fs.write, path .. ".cmds", table.concat(lines, "\n") .. "\n")
		end
	end

	return path, nil
end

function M.cleanup_temp(path: string): ()
	pcall(tern.fs.remove, path)
	pcall(tern.fs.remove, path .. ".cmds")
end

return M
