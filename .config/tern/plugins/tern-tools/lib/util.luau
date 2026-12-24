-- Tern 工具模块：ID 格式化、shell 参数转义、插件数据目录与平铺 owner 解析

local M = {}

function M.format_id(id: number): string
	return string.format("%.0f", id)
end

function M.shell_quote(value: string): string
	return "'" .. string.gsub(value, "'", "'\\''") .. "'"
end

function M.ensure_data_dir(): ()
	pcall(tern.fs.mkdir, tern.plugin.data)
end

-- 若目标本身是浮窗，解析出它所依附的平铺窗格（`layout:float` 要求 owner 为平铺叶节点）
function M.resolve_tiled_owner(cx: any, pane_id: number): number
	local pane = cx.session:pane(pane_id)
	if not pane or not pane.floating then
		return pane_id
	end
	local tab = cx.session:tab_of(pane_id)
	local layout = tab and cx.session:layout(tab) or nil
	if layout and type(layout.floats) == "table" then
		for _, f in ipairs(layout.floats) do
			if f.pane == pane_id and type(f.over) == "number" then
				return f.over
			end
		end
	end
	return pane_id
end

return M
