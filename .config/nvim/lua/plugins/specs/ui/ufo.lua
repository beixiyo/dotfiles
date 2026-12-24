-- nvim-ufo：折叠增强
-- 特性：
--   - provider 选择链：lsp → treesitter → indent fallback
--   - 折叠预览：zp 浮窗看折起内容
--   - 虚拟文本：折起首行尾部 "42 lines"
-- 与其他配置：
--   treesitter/lsp 的 foldmethod=expr 会被 ufo 覆盖（它会切 manual 并自行重算）
--   折叠列由 vv-statuscol 通过原生 %C 渲染（默认 foldcolumn=1，避免自动列宽反复扫描折叠树）
-- 键盘开合折叠后显式重绘 statuscolumn，让原生折叠列立即重算宽度
local function refresh_statuscol()
  pcall(function()
    require('vv-statuscol').refresh()
  end)
end

local function has_closed_folds()
  local line_count = vim.api.nvim_buf_line_count(0)
  for row = 1, line_count do
    if vim.fn.foldclosed(row) > 0 then return true end
  end
  return false
end

local function toggle_all_folds()
  local ufo = require('ufo')
  if has_closed_folds() then
    ufo.openAllFolds()
  else
    ufo.closeAllFolds()
  end
  refresh_statuscol()
end

local function current_fold_buffer()
  local ok, fold = pcall(require, 'ufo.fold')
  local fb = ok and fold.get(vim.api.nvim_get_current_buf()) or nil
  if not fb then
    vim.notify('No ufo folds', vim.log.levels.INFO)
    return
  end
  return fb
end

local function fold_kinds(fb)
  local seen = {}
  local kinds = {}
  for _, range in ipairs(fb.foldRanges or {}) do
    if range.kind and not seen[range.kind] then
      seen[range.kind] = true
      kinds[#kinds + 1] = range.kind
    end
  end
  table.sort(kinds)
  return kinds
end

local function toggle_kind_folds(kinds, label, fb)
  fb = fb or current_fold_buffer()
  if not fb then return end

  local kind_set = {}
  for _, kind in ipairs(kinds) do
    kind_set[kind] = true
  end

  local ranges = {}
  local has_closed = false
  for _, range in ipairs(fb.foldRanges or {}) do
    if range.kind and kind_set[range.kind] then
      local start_lnum = range.startLine + 1
      local end_lnum = range.endLine + 1
      ranges[#ranges + 1] = { start_lnum, end_lnum }
      has_closed = has_closed or fb.foldedLines[start_lnum] ~= false and fb.foldedLines[start_lnum] ~= nil
    end
  end

  if #ranges == 0 then
    vim.notify('No ' .. label .. ' folds', vim.log.levels.INFO)
    return
  end

  if has_closed then
    for _, range in ipairs(ranges) do
      fb:openFold(range[1])
      vim.cmd('silent! ' .. range[1] .. 'foldopen!')
    end
  else
    table.sort(ranges, function(a, b)
      return a[1] == b[1] and a[2] < b[2] or a[1] > b[1]
    end)

    local cmds = {}
    for _, range in ipairs(ranges) do
      fb:closeFold(range[1], range[2])
      cmds[#cmds + 1] = range[1] .. 'foldclose'
    end
    vim.cmd(table.concat(cmds, '|'))
  end

  refresh_statuscol()
end

local function pick_kind_fold()
  local fb = current_fold_buffer()
  if not fb then return end

  local kinds = fold_kinds(fb)
  if #kinds == 0 then
    vim.notify('No fold kinds', vim.log.levels.INFO)
    return
  end

  vim.ui.select(kinds, { prompt = 'Fold kind' }, function(kind)
    if not kind then return end
    toggle_kind_folds({ kind }, kind, fb)
  end)
end

---@type PackSpec
return {
  desc = '折叠增强',
  url = 'https://github.com/kevinhwang91/nvim-ufo',
  main = 'ufo',
  dependencies = { 'https://github.com/kevinhwang91/promise-async', 'beixiyo/vv-icons.nvim' },

  event = { 'BufReadPost', 'BufNewFile' },
  keys = {
    { 'zR', toggle_all_folds,                                                         desc = 'Toggle all folds' },
    { 'zC', function() toggle_kind_folds({ 'comment' }, 'comment') end,               desc = 'Toggle comment folds' },
    { 'zI', function() toggle_kind_folds({ 'imports' }, 'imports') end,               desc = 'Toggle import folds' },
    { 'zK', pick_kind_fold,                                                           desc = 'Pick fold kind' },
    { 'zr', function() require('ufo').openFoldsExceptKinds() refresh_statuscol() end,  desc = 'Open more folds' },
    { 'zm', function() require('ufo').closeFoldsWith() refresh_statuscol() end,        desc = 'Close more folds' },
    { 'zp', function()
        local winid = require('ufo').peekFoldedLinesUnderCursor()
        if not winid then vim.notify('No fold under cursor', vim.log.levels.INFO) end
      end, desc = 'Preview fold' },
  },

  config = function()
    local ufo = require('ufo')
    local details = require('plugins.specs.code.render-markdown.details')
    -- ufo 要求 foldlevel / foldlevelstart 足够大
    vim.o.foldlevel = 99
    vim.o.foldlevelstart = 99
    vim.o.foldenable = true

    --- 折起行虚拟文本：基线复刻 ufo 默认 handler（截断 + ' ⋯ ' UfoFoldedEllipsis），
    --- 末尾拼 vv-symbols 引用计数。折叠时 eol 幽灵文本被 ufo 接管，
    --- 不拼进来则函数一折叠 refs 就不可见；refs 异步到达后 ufo 更新循环会重渲染折起行
    ---@param virtText table
    ---@param lnum integer 1-based
    ---@param endLnum integer
    ---@param width integer
    ---@param truncate fun(text: string, width: integer): string
    ---@param ctx UfoFoldVirtTextHandlerContext
    ---@return table
    local function virt_text_with_refs(virtText, lnum, endLnum, width, truncate, ctx)
      virtText = details.fold_text(ctx, lnum, endLnum) or virtText

      local refs
      local ok_symbols, symbols = pcall(require, 'vv-symbols')
      if ok_symbols and ctx and ctx.bufnr then
        local ok, chunks = pcall(symbols.reference_chunks, ctx.bufnr, lnum)
        refs = ok and chunks or nil
      end

      local suffix = ' ⋯ '
      local refs_width = 0
      if refs then
        refs_width = 2
        for _, chunk in ipairs(refs) do
          refs_width = refs_width + vim.fn.strdisplaywidth(chunk[1])
        end
      end

      local new_virt_text = {}
      local target_width = width - vim.fn.strdisplaywidth(suffix) - refs_width
      local cur_width = 0
      for _, chunk in ipairs(virtText) do
        local chunk_text = chunk[1]
        local chunk_width = vim.fn.strdisplaywidth(chunk_text)
        if target_width > cur_width + chunk_width then
          table.insert(new_virt_text, chunk)
        else
          chunk_text = truncate(chunk_text, target_width - cur_width)
          table.insert(new_virt_text, { chunk_text, chunk[2] })
          chunk_width = vim.fn.strdisplaywidth(chunk_text)
          -- truncate 返回宽度可能小于参数，用空格补齐
          if cur_width + chunk_width < target_width then
            suffix = suffix .. (' '):rep(target_width - cur_width - chunk_width)
          end
          break
        end
        cur_width = cur_width + chunk_width
      end
      if refs then
        table.insert(new_virt_text, { '  ', 'UfoFoldedFg' })
        vim.list_extend(new_virt_text, refs)
      end
      table.insert(new_virt_text, { suffix, 'UfoFoldedEllipsis' })
      return new_virt_text
    end

    local function is_fallback_err(err)
      return type(err) == 'string' and err:find('UfoFallbackException', 1, true) ~= nil
    end

    local function is_oob_err(err)
      return type(err) == 'string' and err:find('Index out of bounds', 1, true) ~= nil
    end

    -- Neovim LanguageTree 在特定编辑/undo 序列下会残留越界旧树，增量 parse 仍沿用越界尾部，
    -- 使 markdown folds.scm 的 (#trim! @fold) -> get_node_text 抛 Index out of bounds
    -- 先 invalidate(true) 清空缓存树重算一次以修复共享语法树；仍失败再降级 indent
    local function treesitter_or_indent(bufnr)
      local ok, res = pcall(ufo.getFolds, bufnr, 'treesitter')
      if ok then return res end

      if is_oob_err(res) then
        if not vim.api.nvim_buf_is_loaded(bufnr) then return nil end

        local p_ok, parser = pcall(vim.treesitter.get_parser, bufnr)
        if p_ok and parser then
          parser:invalidate(true)
          ok, res = pcall(ufo.getFolds, bufnr, 'treesitter')
          if ok then return res end
        end
      end

      if is_fallback_err(res) or is_oob_err(res) then
        return ufo.getFolds(bufnr, 'indent')
      end

      return require('promise').reject(res)
    end

    -- lsp → treesitter → indent 三级 fallback
    -- 数组写法 { "lsp", "treesitter" } 只支持两级，treesitter 失败会抛 UfoFallbackException
    -- 无法降级，导致切窗口/隐藏 toggleterm 后重算折叠时报错
    local function lsp_ts_indent(bufnr)
      return ufo.getFolds(bufnr, 'lsp'):catch(function(err)
        if is_fallback_err(err) then
          return treesitter_or_indent(bufnr)
        end
        return require('promise').reject(err)
      end)
    end

    local function markdown_folds(bufnr)
      local function merge(ranges)
        local fb = require('ufo.fold').get(bufnr)
        if not fb or fb:filetype() ~= 'markdown' then return ranges end
        -- UFO 在同一 buffer 多窗显示时也会应用默认关闭列表，只在首次扫描标记
        return details.folds(bufnr, ranges or {}, not fb.scanned)
      end

      -- 无 Markdown 折叠服务时不等 UFO 的 LSP 启动探测，避免先露出正文再突然收起
      local clients = vim.lsp.get_clients({ bufnr = bufnr, method = 'textDocument/foldingRange' })
      if #clients > 0 then return lsp_ts_indent(bufnr):thenCall(merge) end
      return require('promise').resolve(treesitter_or_indent(bufnr)):thenCall(merge)
    end

    -- UFO 会复用折起行的标题。切换折叠栏时只清掉已收起的 Details 标题缓存，
    -- 不重算折叠树，也不动窗口中手动开合的状态
    vim.api.nvim_create_autocmd('OptionSet', {
      group = vim.api.nvim_create_augroup('VVMarkdownFoldColumn', { clear = true }),
      pattern = 'foldcolumn',
      callback = function()
        if vim.bo.filetype ~= 'markdown' then return end
        local fb = require('ufo.fold').get(vim.api.nvim_get_current_buf())
        if not fb then return end
        for _, range in ipairs(fb.foldRanges) do
          local lnum = range.startLine + 1
          local is_details = range.kind == 'details' or range.kind == 'details_closed'
          if is_details and fb:lineIsClosed(lnum) then fb:closeFold(lnum, range.endLine + 1) end
        end
      end,
    })

    ---@type UfoConfig
    ufo.setup({
      open_fold_hl_timeout = 150,
      fold_virt_text_handler = virt_text_with_refs,
      close_fold_kinds_for_ft = { markdown = { 'details_closed' } },
      preview = {
        win_config = {
          border = 'rounded',
          winhighlight = 'Normal:Folded',
          winblend = 0,
        },
        mappings = {
          scrollU = '<C-u>',
          scrollD = '<C-d>',
          jumpTop = '[',
          jumpBot = ']',
        },
      },
      provider_selector = function(_, filetype, buftype)
        -- 特殊 buffer 关掉 ufo（让 statuscol 的 ft_ignore 统一管）
        if buftype ~= '' then return '' end
        -- 新建/空 filetype 的 buffer 没有 LSP/treesitter parser，ufo 会抛 UfoFallbackException 无法降级
        if filetype == '' then return '' end
        if filetype == 'markdown' then return markdown_folds end
        return lsp_ts_indent
      end,
    })
  end,
}
