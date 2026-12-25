# 保存后的回调、乐观更新与并发

## `useMutation` 和 `mutate` 的回调区别

`onSuccess` 可以写在两个地方：`useMutation` 里，每次保存成功都会执行；传给 `mutate`，只跟踪最近一次调用

例如连续保存两次标题，第一次改成 A，还没等请求返回就又改成 B：

```ts
const { mutate } = useMutation({
  mutationFn: saveTitle,
  onSuccess: (_, title) => console.log('useMutation', title),
})

function handleSaveBoth() {
  mutate('A', { onSuccess: () => console.log('mutate A') })
  mutate('B', { onSuccess: () => console.log('mutate B') })
}
```

假设组件没有卸载，两次保存都成功，A 先返回。实际只打印三行：

```text
useMutation A
useMutation B
mutate B
```

**为什么没有 `mutate A`？** 两次保存是独立的操作，但这个 `useMutation` 只跟踪最近一次调用

- 提交 B 不会取消 A 的请求。A 保存成功，仍会触发写在 `useMutation` 里的 `onSuccess`，所以有 `useMutation A`
- 但组件已经从跟踪 A 切换到跟踪 B，不再执行提交 A 时单独传入的 `onSuccess`，所以没有 `mutate A`

关键是**最后调用的是谁，不是最后返回的是谁**：

| 提交和返回顺序          | `useMutation` 的回调 | `mutate` 的回调 |
| ----------------------- | -------------------- | --------------- |
| 连续提交 A、B，A 先返回 | A → B                | 只有 B          |
| 连续提交 A、B，B 先返回 | B → A                | 只有 B          |
| 等 A 完成后再提交 B     | A → B                | A → B           |

- 每次保存成功都要更新缓存 → 写在 `useMutation` 的 `onSuccess` 里
- 只为最后一次提交弹提示或跳转 → 写在 `mutate` 的 `onSuccess` 里。若组件在请求完成前卸载，这个回调也不会执行
- 需要独立处理每次请求的结果 → 用 `mutateAsync`，每次调用都会返回独立的 Promise，分别处理成功和失败

Mutation 默认不会把响应合并进列表或详情。先看全局回调或数据层有没有处理，避免在组件里再同步一次

**注意**：`mutationFn` 成功后，如果 `useMutation` 里的 `onSuccess` 抛出异常，也会触发 `onError`，所以不要无条件回滚

## 只有输入框：回车、失焦和自动保存

**没编辑时显示查询结果，有草稿时显示草稿**：`value={draft?.text ?? title}`

别用 `useState(title)` 复制一份标题：它只取初始值，之后手机改了标题，输入框也不会跟着变。反过来，每次查询更新都调用 `setDraft`，又会覆盖用户正在打的字

| 操作                            | 输入框 | 查询缓存里的确认值 |
| ------------------------------- | ------ | ------------------ |
| 还没编辑，收到手机改好的标题 C  | C      | C                  |
| 输入 A，按回车保存              | A      | C                  |
| A 还没返回，继续输入 B          | B      | C                  |
| A 保存成功，B 还没提交          | B      | A                  |
| 随后 B 保存成功，清除这一版草稿 | B      | B                  |

如果 A 被拒绝，缓存仍是 C，输入框仍是 B。**`isSuccess` 和 `isError` 描述的是最近一次提交，不是当前输入。** B 还没提交，不能显示「B 已保存」或「B 保存失败」

### 共用一份草稿、一个提交入口

`title` 是 `useQuery` 用 `titleKey` 读到的标题字符串，`saveTitle` 返回保存后的标题。下面三段代码放在同一个编辑器里，切换文章时用 `key={articleId}` 隔离草稿

```ts
type Draft = { text: string }

const [draft, setDraft] = useState<Draft | null>(null)
const [composing, setComposing] = useState(false)
const lastSubmitted = useRef<Draft | null>(null)

const { mutate, variables, error } = useMutation({
  scope: { id: `title:${articleId}` },
  mutationFn: (next: Draft) => saveTitle(next.text),
  onSuccess(saved, sent) {
    queryClient.setQueryData(titleKey, saved)
    setDraft((current) => current === sent ? null : current)
  },
})

const submit = useCallback((retry = false) => {
  if (!draft || composing) return
  if (lastSubmitted.current === draft && !retry) return
  lastSubmitted.current = draft
  mutate(draft)
}, [draft, composing, mutate])
```

- **防止旧响应清掉新输入**：每次编辑都创建新对象。`sent` 是这次传给 `mutate` 的对象，`current` 是此刻的草稿。即使从 A 改成 B 又改回 A，也不是同一版
- **防止重复提交**：回车后马上失焦，`lastSubmitted` 让同一版只提交一次。若已改成 B，仍能提交，`scope.id` 让 B 的请求排在 A 后面

### 自动保存：停下输入 500 毫秒后提交

```ts
useEffect(() => {
  if (!autoSave || !draft || composing) return
  const timer = setTimeout(submit, 500)
  return () => clearTimeout(timer)
}, [autoSave, draft, composing, submit])
```

### 回车或失焦：立即提交

单行输入框按回车走表单的 `onSubmit`，不必再监听 `keydown`。失焦和定时器都调用同一个 `submit()`，只有用户在服务端明确拒绝后主动重试，才允许重发同一版

```tsx
const inputId = useId()
const failed = error !== null
  // 上次失败不代表这次失败
  && variables === draft
const canRetry = failed && isSaveRejected(error)

return (
  <form
    method="post"
    onSubmit={ (event) => {
      event.preventDefault()
      submit(canRetry)
    } }
  >
    <label htmlFor={ inputId }>标题</label>
    <input
      id={ inputId }
      name="title"
      value={ draft?.text ?? title }
      onChange={ (e) => setDraft({ text: e.target.value }) }
      onCompositionStart={ () => setComposing(true) }
      onCompositionEnd={ () => setComposing(false) }
      onBlur={ () => submit() }
    />
    { failed && <span role="alert">标题保存未确认</span> }
    <button type="submit" hidden={ !canRetry }>重试保存</button>
  </form>
)
```

- `null` 表示没有草稿，`''` 表示用户主动清空。用 `??` 而不是 `||`，否则删到最后一个字时旧标题会重新出现
- `isSaveRejected` 由业务判断。超时不代表服务端没写入，结果未知时先核实，不要自动重发
- 卸载会取消尚未触发的定时器。切换前不能丢输入时，要先完成保存或把草稿留在编辑器外

## 乐观更新

### 1. 输入框和固定 UI 分别显示什么？

点赞这类操作没有输入草稿，点击就提交。编辑文章时，要分清同一个页面上的两处标题：

- **输入框** 显示草稿 `draft`。用户每打一个字，输入框就跟着变，这是正常编辑
- **固定 UI** 指只读的展示位置，比如正文上方的标题。点保存后，不等服务端确认就先把这里的标题改掉，这才是乐观更新

| 操作                               | 输入框 | 正文上方的标题 |
| ---------------------------------- | ------ | -------------- |
| 把「初稿」改成 A，还没点保存       | A      | 初稿           |
| 点保存，调用 `save.mutate('A')`    | A      | A              |
| A 还在保存，继续输入 B，没再点保存 | B      | A              |

`save.variables` 是上次提交的 A，不是正在输入的 B。保存成功后，正文标题显示服务端返回的值；请求被拒绝，正文标题恢复「初稿」。**两种情况下，输入框都保留 B**

下面演示正文标题怎么提前更新，假设编辑期间没有外部更新，直接提交字符串。若沿用上一节的 `mutate(draft)`

```tsx
const [draft, setDraft] = useState(title)
const inputId = useId()
const save = useMutation({
  mutationFn: saveTitle,
  onSuccess: (saved) => queryClient.setQueryData(titleKey, saved),
})

return (
  <form
    method="post"
    onSubmit={ (event) => {
      event.preventDefault()
      save.mutate(draft)
    } }
  >
    <h1>{ save.isPending ? save.variables : title }</h1>
    <label htmlFor={ inputId }>编辑标题</label>
    <input id={ inputId } name="title" value={ draft } onChange={ (e) => setDraft(e.target.value) } />
    <button type="submit" disabled={ save.isPending }>保存</button>
  </form>
)
```

### 2. 多个固定 UI 要不要一起乐观更新？

正文和侧栏是两个独立组件，都从 `titleKey` 读取标题。保存成功后，两处都会更新。**要决定的是：保存 A 期间，侧栏显示 A 还是「初稿」？**

| 希望提前更新哪里               | 正文标题 | 侧栏标题 | `titleKey` 缓存 | 做法                                      |
| ------------------------------ | -------- | -------- | --------------- | ----------------------------------------- |
| 只更新正文标题                 | A        | 初稿     | 初稿            | 沿用上例，只有 `<h1>` 读 `save.variables` |
| 正文和侧栏都更新，其他组件不变 | A        | A        | 初稿            | 侧栏通过 `useMutationState` 读取提交值    |
| 所有读取这份缓存的组件都更新   | A        | A        | A               | 在 `onMutate` 里改共享缓存                |

**只让指定组件同步**：给上面的 `useMutation` 加上 `mutationKey: ['saveTitle', articleId]`，侧栏按这个 key 查找正在保存的标题：

```ts
const [pendingTitle] = useMutationState({
  filters: { mutationKey: ['saveTitle', articleId], status: 'pending' },
  select: (mutation) => mutation.state.variables,
})
const sidebarTitle = typeof pendingTitle === 'string' ? pendingTitle : title
```

`useMutationState` 返回数组。这里能直接取第一项，前提是这篇文章同时最多只有一笔提交在等待结果

**直接改共享缓存**：用下面的 `save` 替换编辑器里的 `save`。正文标题和侧栏都直接读 `title`，输入框仍读 `draft`。使用其他查询键的列表不会自动更新

下面的回滚写法要求保存期间没有其他操作修改这份缓存

```ts
const save = useMutation({
  mutationFn: saveTitle,
  onMutate: async (next) => {
    await queryClient.cancelQueries({ queryKey: titleKey })
    const previous = queryClient.getQueryData<string>(titleKey)
    queryClient.setQueryData(titleKey, next)
    return previous
  },
  onSuccess: (saved) => queryClient.setQueryData(titleKey, saved),
  onError: (error, _, previous) => {
    if (isSaveRejected(error)) queryClient.setQueryData(titleKey, previous)
  },
})
```

- `cancelQueries` 取消正在读取旧标题的请求，避免它返回后覆盖 A，挡不住后来发起的新请求
- `onMutate` 返回的「初稿」会传给 `onError` 的第三个参数 `previous`
- `isSaveRejected` 由业务实现。只有服务端明确拒绝了这次保存，才恢复旧标题

### 3. 会不会连续提交，或在多台设备上修改？

**同一设备连续保存**：连续提交 A、B 时，默认请求可以并行，可能导致旧值 A 覆盖新值 B

要按提交顺序保存，给 `useMutation` 设置 `scope: { id: 'article-1' }`。`scope.id` 是队列名，相同 ID 的保存操作共用一条队列，`mutationFn` 串行执行。只设置相同的 `mutationKey` 不会排队

**调用 `mutate` 是提交，执行 `mutationFn` 才是发请求。** 用上面先改缓存的写法，给 A、B 设置相同的 `scope.id`：

| 操作                           | `onMutate`（先改缓存） | `mutationFn`（发保存请求） |
| ------------------------------ | ---------------------- | -------------------------- |
| 点保存 A                       | 写入 A                 | 发出 A                     |
| 继续输入 B，没点保存           | 不执行，缓存仍是 A     | 不发新请求                 |
| 点保存 B，A 还没返回           | 可以先写入 B           | B 排队                     |
| A 成功或失败，相关回调处理完毕 | B 已经写过缓存了       | 这时才发出 B               |

**请求串行，缓存仍可能被覆盖。** A 被拒绝时恢复「初稿」，或 A 成功后写回 A，都会盖掉已经显示的 B

允许连续提交时，优先让缓存只存已确认的标题。正文标题用 `save.variables` 显示正在保存的 B。若侧栏也要同步，按提交顺序选出最新一笔，不能直接取待保存数组的第一项

**电脑和手机同时修改**：队列只在本地的 `MutationCache` 内生效

- 电脑上还有草稿 B：收到手机保存的 C 时，保留 B，不要重置输入框
- 两台设备都提交了修改：要防止互相覆盖，先确认服务端能否识别并拒绝基于旧版本的修改
