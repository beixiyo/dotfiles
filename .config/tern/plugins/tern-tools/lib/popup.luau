-- 悬浮小终端管理（Ctrl+` 与 Neovim <leader>tt / open_at）
-- 每个平铺窗格维护一个可 park 保活的浮窗真终端，支持按目录打开、空闲自动 cd 及 owner 关闭时自动回收

local util = require("./util")

local M = {}

local POPUP_FLOAT_SIZE = { 0.9, 0.9 }

local popup_by_owner: { [number]: number } = {}
local owner_by_popup: { [number]: number } = {}
local popup_last_cwd: { [number]: string } = {}

local function clear_pair(owner: number, popup: number): ()
	if popup_by_owner[owner] == popup then
		popup_by_owner[owner] = nil
	end
	owner_by_popup[popup] = nil
	popup_last_cwd[popup] = nil
end

local function ensure_popup(cx: any, owner: number, dir: string?, cd_if_exists: boolean): ()
	local owner_pane = cx.session:pane(owner)
	if not owner_pane then
		return
	end

	local target_dir = (dir and dir ~= "") and dir or owner_pane.cwd
	local existing = popup_by_owner[owner]
	if existing then
		local existing_pane = cx.session:pane(existing)
		if existing_pane and existing_pane.exited == nil then
			if not existing_pane.floating or existing_pane.parked then
				cx.layout:float(existing, owner, "br", { focus = true, size = POPUP_FLOAT_SIZE })
			end
			cx.layout:focus(existing)

			-- `open_at(dir)` 传入新目录且浮窗 shell 空闲时，自动 cd 到目标目录
			if cd_if_exists and target_dir and target_dir ~= "" and popup_last_cwd[existing] ~= target_dir then
				if existing_pane.running == nil then
					pcall(function()
						cx:run(existing, "cd " .. util.shell_quote(target_dir) .. " && clear\r")
					end)
					popup_last_cwd[existing] = target_dir
				end
			end
			return
		end
		clear_pair(owner, existing)
	end

	local popup = cx.layout:split(owner, "right", { cwd = target_dir })
	if not popup then
		cx:toast("error", "Popup Terminal", "Failed to create floating terminal")
		return
	end

	popup_by_owner[owner] = popup
	owner_by_popup[popup] = owner
	if target_dir and target_dir ~= "" then
		popup_last_cwd[popup] = target_dir
	end

	cx.layout:float(popup, owner, "br", { focus = true, size = POPUP_FLOAT_SIZE })
	cx.layout:focus(popup)
end

function M.toggle(cx: any, explicit_cwd: string?): ()
	local focused = cx.session:focused()
	if not focused then
		return
	end

	-- 当前焦点就在浮窗终端里 → park 保活收起，焦点还给 owner
	local owner_of_focused = owner_by_popup[focused]
	if owner_of_focused then
		cx.layout:park(focused)
		if cx.session:pane(owner_of_focused) then
			cx.layout:focus(owner_of_focused)
		end
		return
	end

	local owner = util.resolve_tiled_owner(cx, focused)
	ensure_popup(cx, owner, explicit_cwd, false)
end

function M.open_at(cx: any, explicit_cwd: string?): ()
	local focused = cx.session:focused()
	if not focused then
		return
	end
	local owner = owner_by_popup[focused] or util.resolve_tiled_owner(cx, focused)
	ensure_popup(cx, owner, explicit_cwd, true)
end

function M.on_pane_closed(pane_id: number, cx: any): ()
	-- 浮窗终端本身被关闭
	local owner = owner_by_popup[pane_id]
	if owner then
		clear_pair(owner, pane_id)
	end

	-- owner 关闭时自动回收其处于 park 态的浮窗终端，避免孤儿常驻
	local popup = popup_by_owner[pane_id]
	if popup then
		clear_pair(pane_id, popup)
		if cx then
			local p = cx.session:pane(popup)
			if p and p.parked then
				pcall(function()
					cx.layout:close(popup)
				end)
			end
		end
	end
end

return M
