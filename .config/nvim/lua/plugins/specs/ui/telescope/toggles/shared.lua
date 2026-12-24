local Glob = require('vv-utils.glob')
local Keys = require('vv-utils.keys')
local PathCompletion = require('vv-utils.path_completion')

local M = {}

local completion_id = 0

function M.grep_defs()
  return {
    { key = '<M-h>', field = 'hidden', on = 'hidden', off = 'no-hidden' },
    { key = '<M-i>', field = 'no_ignore', on = 'no-ignore', off = 'gitignore' },
    { key = '<M-f>', field = 'fixed_strings', on = 'Fixed-str', off = 'Regex' },
  }
end

function M.build_title(base, state, defs)
  local parts = {}

  for _, def in ipairs(defs) do
    local hint = Keys.display(def.key)
    local label = state[def.field] and def.on or def.off
    parts[#parts + 1] = label .. ' ' .. hint
  end

  return base .. '  ' .. table.concat(parts, '  ')
end

---按顶层空白拆分 glob 列表，支持单/双引号包裹及空白/引号反斜杠转义，
---保留花括号、字符类内部空白和 glob 自身的反斜杠转义
---@param input string
---@return string[]? tokens
---@return string? error
local function split_whitespace_globs(input)
  local tokens = {}
  local current = {}
  local has_token = false
  local quote = nil ---@type "'"|'"'|nil
  local brace_depth = 0
  local in_class = false
  local index = 1

  local function push()
    if not has_token then return end
    tokens[#tokens + 1] = table.concat(current)
    current = {}
    has_token = false
  end

  while index <= #input do
    local char = input:sub(index, index)
    local next_char = index < #input and input:sub(index + 1, index + 1) or nil

    if quote == "'" then
      if char == "'" then
        quote = nil
      else
        current[#current + 1] = char
      end
      index = index + 1
    elseif quote == '"' then
      if char == '\\' and (next_char == '"' or next_char == '\\') then
        current[#current + 1] = next_char
        index = index + 2
      elseif char == '"' then
        quote = nil
        index = index + 1
      else
        current[#current + 1] = char
        index = index + 1
      end
    else
      if char == '\\' and next_char and (next_char:match('%s') or next_char == '"' or next_char == "'") then
        has_token = true
        current[#current + 1] = next_char
        index = index + 2
      elseif char == '\\' and next_char then
        -- 保留 glob 转义（如 \*、\[、\{、\\）及 Windows 路径反斜杠，交给 Glob.compile 处理
        has_token = true
        current[#current + 1] = char
        current[#current + 1] = next_char
        index = index + 2
      elseif (char == "'" or char == '"') and not in_class then
        has_token = true
        quote = char
        index = index + 1
      elseif char == '[' and not in_class then
        has_token = true
        in_class = true
        current[#current + 1] = char
        index = index + 1
      elseif char == ']' and in_class then
        has_token = true
        in_class = false
        current[#current + 1] = char
        index = index + 1
      elseif char == '{' and not in_class then
        has_token = true
        brace_depth = brace_depth + 1
        current[#current + 1] = char
        index = index + 1
      elseif char == '}' and not in_class then
        has_token = true
        if brace_depth > 0 then brace_depth = brace_depth - 1 end
        current[#current + 1] = char
        index = index + 1
      elseif char:match('%s') and brace_depth == 0 and not in_class then
        push()
        index = index + 1
      else
        has_token = true
        current[#current + 1] = char
        index = index + 1
      end
    end
  end

  if quote then
    return nil, 'unclosed quote in glob pattern'
  end

  push()
  return tokens, nil
end

function M.compile_rg_input(input)
  local comma_sources, split_error = Glob.split(input)
  if not comma_sources then return nil, split_error end
  if #comma_sources > 1 or not input:find('%s') then
    return Glob.compile_rg_list(input)
  end

  local sources, whitespace_error = split_whitespace_globs(input)
  if not sources then return nil, whitespace_error end

  local compiled = {}
  for _, source in ipairs(sources) do
    local patterns, compile_error = Glob.compile_rg(source)
    if not patterns then return nil, compile_error end
    vim.list_extend(compiled, patterns)
  end
  return compiled, nil
end

-- 默认排除 lock 产物：体量大、hash 行超长且几乎无搜索价值；
-- lock 文件通常被 git 跟踪（不在 .gitignore），rg 默认不会跳过
local DEFAULT_EXCLUDE_GLOBS = {
  'pnpm-lock.yaml',
  'package-lock.json',
  'yarn.lock',
  'bun.lockb',
  'bun.lock',
  'deno.lock',
  'Cargo.lock',
  'go.sum',
}

function M.build_rg_args(state, base_additional_args, opts)
  local args = {}
  if type(base_additional_args) == 'function' then
    vim.list_extend(args, base_additional_args(opts) or {})
  elseif type(base_additional_args) == 'table' then
    vim.list_extend(args, base_additional_args)
  end

  if state.hidden then args[#args + 1] = '--hidden' end
  if state.no_ignore then args[#args + 1] = '--no-ignore' end
  if state.fixed_strings then args[#args + 1] = '--fixed-strings' end

  local globs = assert(M.compile_rg_input(state.glob_input))
  if #globs > 0 and not state.glob_input:match('%u') then
    args[#args + 1] = '--glob-case-insensitive'
  end

  for _, glob in ipairs(globs) do
    args[#args + 1] = '--glob'
    args[#args + 1] = glob
  end

  -- 用户显式给出 glob（M-p）时完全尊重用户意图，可借此搜 lock 等默认排除项
  if state.glob_input == '' then
    for _, exclude in ipairs(DEFAULT_EXCLUDE_GLOBS) do
      args[#args + 1] = '--glob'
      args[#args + 1] = '!' .. exclude
    end
  end
  return args
end

function M.attach_toggle_mappings(prompt_bufnr, map, state, defs, title, create_finder)
  local action_state = require('telescope.actions.state')
  local function refresh()
    local picker = action_state.get_current_picker(prompt_bufnr)
    pcall(function() picker.prompt_border:change_title(title()) end)
    picker:refresh(create_finder(), { reset_prompt = false })
  end

  for _, def in ipairs(defs) do
    map('i', def.key, function()
      state[def.field] = not state[def.field]
      refresh()
    end)
  end

  return refresh
end

function M.attach_glob_input(map, state, cwd, refresh)
  completion_id = completion_id + 1
  local callback_name = '__vv_telescope_glob_complete_' .. completion_id
  _G[callback_name] = function(arglead, cmdline, cursor_pos)
    local input = cmdline or arglead or ''
    local cursor = math.max(0, math.min(cursor_pos or #input, #input))
    local result = PathCompletion.glob(input, { cwd = cwd or vim.fn.getcwd(), cursor = cursor })
    local before = input:sub(1, result.start_col)
    local after = input:sub(cursor + 1)
    return vim.tbl_map(function(item) return before .. item.word .. after end, result.items)
  end

  map('i', '<M-p>', function()
    local function cleanup()
      _G[callback_name] = nil
    end

    local ok, input_error = pcall(vim.ui.input, {
      prompt = 'Glob: ',
      default = state.glob_input,
      completion = 'customlist,v:lua.' .. callback_name,
    }, function(input)
      cleanup()
      if input == nil then return end
      local _, glob_error = M.compile_rg_input(input)
      if glob_error then
        vim.notify('Telescope glob: ' .. glob_error, vim.log.levels.ERROR)
        return
      end
      state.glob_input = vim.trim(input)
      refresh()
    end)
    if not ok then
      cleanup()
      error(input_error)
    end
  end)
end

return M
