# Pack 引擎契约

本文是 `.config/nvim/lua/pack` 的 owner 文档，描述当前 `PackSpec`、加载阶段、命令和验证方式。实现变化时同步更新本文件

## 处理流程

1. `scan.collect()` 扫描 `lua/plugins/specs/<category>/<id>.lua` 和 `<id>/init.lua`，按 `category/id` 排序，同 `priority` 的加载顺序固定
2. 路径补齐 `id`、`category`，同名时目录 spec 优先
3. `dev.redirect()` 在下载前把匹配的远程 spec 重定向到 `vendors/`
4. 根据 user-picks、VSCode 白名单和 `cond` 分成 active/disabled
5. URL 去重后调用 `vim.pack.add`，只安装、不挂 rtp；挂载统一由 `loader.load()` 的 `packadd` 完成
6. spec 按 `priority` 降序分发到 eager、声明式 lazy 或 manual
7. `loader.load()` 依次处理 rtp、build、init、dependencies、packadd、main、opts 和 config
8. `ondemand.setup()` 为尚未加载的远程 lazy 插件注册按需兜底

## Spec 字段

| 字段                                    | 契约                                                                    |
| --------------------------------------- | ----------------------------------------------------------------------- |
| `desc`                                  | PluginManager 描述；项目规范要求填写，引擎类型仍允许缺省                |
| `url` / `dir`                           | 二选一；smoke 会拒绝同时存在或同时缺失                                  |
| `main`                                  | 主 Lua 模块；缺省时按仓库名和 `lua/` 顶层目录推断；`false` 跳过 require |
| `id` / `category`                       | 缺省时由路径补齐                                                        |
| `name`                                  | 覆盖 `packadd` 名称                                                     |
| `dependencies`                          | URL 字符串或 `{ src, version? }` 数组；先于主插件 `packadd`             |
| `priority`                              | 默认 0，数值越大越早分发                                                |
| `init`                                  | `function(plugin)`，在主插件 `packadd` 前执行                           |
| `opts`                                  | table 或 `function(plugin): table`                                      |
| `config`                                | `function(plugin, opts)`；缺省时调用 `require(main).setup(opts)`        |
| `build`                                 | Ex 命令字符串、shell 命令字符串或 argv 字符串数组                       |
| `version` / `branch` / `tag` / `commit` | 按 `commit > tag > version > branch` 归一化到 `vim.pack.Spec.version`   |
| `cond`                                  | false 或返回 false 的函数会禁用 spec                                    |
| `loadInVSCode`                          | VSCode-Neovim 白名单，默认 false                                        |
| `dev`                                   | true 强制尝试本地，false 禁止自动本地重定向                             |

`vim.pack.Spec.version` 接受 branch、tag、commit 字符串或 `vim.VersionRange`。已有插件不会因再次 `vim.pack.add` 自动切到新 revision，需要执行 `vim.pack.update`

## 懒加载字段

- `event`: 字符串或数组；支持 `Event pattern` 形式
- `ft`: FileType 字符串或数组
- `cmd`: 首次调用占位命令时加载，再通过 `nvim_cmd` 结构化重放
- `keys`: table 或 `function(plugin): table`
- `lazy = 'manual'`: 启动期调用 `config(plugin, { load = fn })`，由 spec 决定何时执行真实加载

`keys` 条目格式：

```lua
{
  '<leader>x',
  '<cmd>Example<cr>',
  mode = 'n',
  desc = 'Example',
  ft = 'lua',
  expr = false,
  nowait = false,
  silent = true,
  remap = false,
}
```

边界：

- `mode` 默认只包含 `'n'`
- `ft` 会创建 buffer-local 占位映射
- rhs 缺省时，加载后由插件自己的映射接管
- rhs 为 `'<Nop>'` 或空串时直接安装真实映射，不触发加载
- 首次触发会删除占位、加载插件、安装真实 rhs，再以 `<Ignore>` 前缀重放 lhs

## 未加载期间的可见性

远程 lazy 插件在触发前不在 rtp 上：它的 `plugin/` 脚本不会在启动期执行，`ftplugin/`、`syntax/`、`queries/`、`autoload/` 也要到加载后才可见。除声明的触发器外，`ondemand.lua` 兜住三条使用路径：

| 路径                    | 行为                                                                                     |
| ----------------------- | ---------------------------------------------------------------------------------------- |
| `require('<插件模块>')` | 先完整加载所属 spec（含 `config`）再解析模块；只作为 `dependencies` 出现的库仅 `packadd` |
| 未定义的用户命令        | 命令名前缀与插件名匹配（最长匹配）时加载该插件，如 `:ConformInfo` → conform.nvim         |
| `:help`                 | 首次进入命令行时把未加载插件追加到 rtp 末尾，`doc/tags` 可查；不执行其 `plugin/`         |

边界：

- 用 `pcall(require, 'x')` 探测 lazy 插件是否存在会触发加载；判断是否已加载用 `require('pack.loader').is_loaded(name)`
- 命令名与插件名对不上的命令需写进 spec 的 `cmd`
- 依赖插件自带 `ftplugin/`、`syntax/` 等运行时文件、且要在加载前生效的场景，需加对应的 `ft` 触发器
- 本地 vendor（`dir`）不在兜底范围，仍只由自己的触发器加载

## 本地开发重定向

`dev.lua` 默认在 `vendors/` 查找 URL 命中 `beixiyo` 的同名仓库：

- 自动命中且本地存在：`url` 转为 `dir`
- 自动命中但本地不存在：按 `fallback` 回退远程或跳过
- `dev = true`：强制尝试本地，缺失时给出警告
- `dev = false`：即使命中 pattern 也保持远程
- 原 URL 保存在 `_dev_origin_url`

使用 `:PackDev` 查看全部重定向，或 `:PackDev <name>` 查看单项判定

## LuaLS 类型库

- `scripts/gen-luarc.ts` 生成根 `.luarc.json` 和 `.luarc-libraries.json`；后者记录各 vendor 的直接 `require` 依赖。从 Neovim 调用时传入当前实例的数据目录并继承 `VIMRUNTIME`，独立运行时通过 PATH 中的 `nvim` 查询两者
- LuaLS 按最近 marker 将 vendor 作为独立项目，通过 `before_init` 调用 `luarc.libraries_for(root)` 注入基础类型和项目依赖
- 新 vendor 尚未写入清单、或清单缺失时，直接位于 `vendors/` 且具有 `lua/` 的插件根仍取得 Neovim/luv 基础类型；不会向其他 Lua 项目注入
- 启动时检查清单缺失、空文件和新增 vendor；安装/更新事件触发延迟生成。手动修改已有插件的依赖后运行 `:PackGenTypes`
- 清单生成不会自动刷新已启动的 LuaLS client；生成后需重启相关 client 或重新打开 Neovim

## Build

- `':Command'`：在 schedule 中先 `packadd`，再执行 Ex 命令
- `'command --flag'`：按空白拆成 argv 后交给 `vim.system`
- `{ 'command', '--flag' }`：直接作为 argv，涉及空格或复杂参数时优先使用

成功后在插件目录写 `.build_done`。`PackChanged` 的 install/update 会删除标记并重跑 build

shell 字符串不会经过 shell 解析，因此不要依赖管道、重定向、引号展开或环境变量展开；需要这些能力时使用显式可执行脚本

## 命令

- `:packupdate [name ...]`（Neovim 内置）
- `:PackStats`
- `:PackStatsEcho`
- `:PackDev [name]`
- `:PackGenTypes`
- `:PluginManager`

## 验证

```vim
:lua require('pack.smoke').run()
```

smoke 是静态结构检查。修改 lazy keymap、command replay、build 或更新生命周期时，还需调用相应生产入口验证真实行为
