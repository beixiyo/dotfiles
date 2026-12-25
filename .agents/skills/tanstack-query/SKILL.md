---
name: tanstack-query
description: >-
  编写、审查、排查或解释 TanStack Query（React Query、Vue Query...）或 TanStack DB 时使用，包括 queryKey、useQuery、useInfiniteQuery、useMutation、QueryClient、invalidateQueries、setQueryData、预取、持久化和 useLiveQuery 关联查询；
  也用于设计、实现或排查前端修改服务端数据的流程，包括表单保存、编辑草稿、自动保存、重复提交、乐观更新、多组件同步和并发修改，不限框架；
---

- **未使用 TanStack 的项目**：直接读 [草稿、保存与并发](references/mutation.md)，参考如何区分草稿和提交值、避免重复提交、同步显示和处理并发
- **使用 TanStack 的项目**：先确认实际安装的包、版本和已有封装。下面的 Query 行为以 v5 为例；迁移 v4/v5 或使用 DB 预发布版时，按对应版本的类型、源码和最小实验核对

## 先分清数据在哪一层

- **Query Cache**：按 `queryKey` 保存查询结果。不同 key 下的同一条记录不会自动同步
- **Observer**：`useQuery` 通过它订阅缓存。`select` 和 `placeholderData` 只影响当前订阅者拿到的结果，不修改共享缓存
- **Mutation Cache**：跟踪每次写操作，不是详情缓存
- **DB Collection**：按行保存数据，可被多个实时查询订阅。先查页面究竟读哪一层，再决定更新哪一层

## 缓存身份与匹配

- 优先用 key factory 集中定义查询键，参考下方结构
- key 包含所有影响查询结果的参数，如筛选、排序、租户、语言。默认哈希忽略普通对象字段顺序，保留数组元素顺序
- 需要同时复用查询配置时，结合 `queryOptions` 封装

```ts
export const userKeys = {
  all: ['users'] as const,

  listPrefix: () => [...userKeys.all, 'list'] as const,
  list: (filters: UserFilters) =>
    [...userKeys.listPrefix(), filters] as const,

  detailPrefix: () => [...userKeys.all, 'detail'] as const,
  detail: (id: string) =>
    [...userKeys.detailPrefix(), id] as const,
}
```

- 普通分页的页码进 key；无限查询由 `pageParam` 驱动，两者不要共用 key
- `getQueryData` 按完整 key 查找单个查询；`getQueriesData` 等批量操作默认支持数组前缀和对象部分字段匹配，精确匹配用 `exact: true`
- `setQueryData` 针对单个 key，可创建缓存；`setQueriesData` 仅更新匹配的已有查询。两者都要不可变更新。单复数指查询数量，不是结果是否为数组

## 为什么没有请求，或请求后界面没变

- `staleTime`：数据更新后多久内算新鲜。过期本身不会触发请求
- `gcTime`：最后一个订阅者离开后，缓存保留多久
- 预取和正式读取应使用相同的 key 和 `staleTime`。只给 `prefetchQuery` 设置 `staleTime`，`useQuery` 仍可能在命中缓存后立即重查

**为什么调用了 `invalidateQueries`，却没发请求？**

它先把匹配的查询标记为失效，**不会删除缓存**。页面仍可显示旧数据。传入 `refetchType: 'none'` 时，只标记，不发请求

默认只重查**活跃查询**：至少有一个组件正在订阅这个 key，并且启用了查询。如果组件都已卸载，或剩下的组件都设置了 `enabled: false`，就不会重查

对于已有数据的活跃查询，还要看 `staleTime`：

| `staleTime` | 会随时间过期吗？ | 默认调用 `invalidateQueries` 会重查吗？ | 手动调用 Hook 的 `refetch()` 呢？ |
| --- | --- | --- | --- |
| `Infinity` | 不会 | 会 | 会 |
| `'static'`（支持该值的版本） | 不会 | 不会 | 会 |

- **请求是否成功**：`await` 完成不等于拿到了新数据。v5 的 `prefetchQuery` 不向调用方抛出请求错误；`invalidateQueries` 默认也不因重查失败而拒绝。需要知道重查是否失败时，检查查询结果或在重查选项中指定 `throwOnError: true`
- **加载与占位状态**：区分 `status` 和 `fetchStatus`。`isLoading` 是 `isPending && isFetching`。展示占位数据时可以是 `success` 且正在请求；后台失败时也可能还有旧数据。检查 `isPlaceholderData` 和错误，不能用 `isFetchedAfterMount` 证明刷新成功

## 持久化查询缓存

`dehydrate` 导出缓存快照，`hydrate` 从快照恢复缓存，两者都不负责读写磁盘。`dehydrate` 默认按 `status === 'success'` 筛选查询：

- **可能保存未确认的修改**：用 `setQueryData` 乐观更新标题后，查询状态也是 `success`。如果只想备份已保存的标题，就在收到服务端确认时写盘
- **可能漏掉已确认的数据**：后台刷新失败后，查询状态变成 `error`，即使内存里还有旧数据，新快照也会跳过这条查询。用新快照覆盖旧备份前，先确认是否需要保留这些数据

## 按问题读

- `useMutation` 回调、乐观更新、`scope.id`、`useMutationState` → [Mutation 生命周期](references/mutation.md)
