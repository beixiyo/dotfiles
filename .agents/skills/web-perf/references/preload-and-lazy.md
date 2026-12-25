# 预热与懒加载

## 1. 不同模块怎么选策略

| 模块类型 | 做法 |
| --- | --- |
| 首屏外的弹窗、抽屉、折叠面板 | 首次打开才挂载 + 后台空闲预热；关掉后保留实例避免丢退出动画 |
| 紧邻首屏的下一视图 / 主详情区 | 首帧后趁鉴权或列表接口等待期间并行预热 |
| 未打开也要收全局事件的重浮层（拖放、快捷键、消息唤醒） | 拆成「轻宿主 + 单向队列」：首屏只挂轻宿主收事件，触发后入队唤醒重组件 |
| 极低频或仅开发态模块 | 纯按需加载，不进预热队列 |

## 2. 预热不能抢首帧和业务请求

- **空闲调度顺序**：通常优先 `requestIdleCallback`，次选 `scheduler.postTask(..., { priority: 'background' })`，最后 `setTimeout` 兜底。注意两者都不保证一定晚于 FCP（长脚本刚结束但首帧未提交时都可能提前触发）；要确保不抢首帧，应在首屏可见或 `requestAnimationFrame` 提交后再发起预热
- **避让业务请求**：接入请求层的在途状态（如查询客户端是否有正在飞的请求）。有业务请求发出时取消尚未触发的后台预热，等请求结束并短暂静默（如 `100~150 ms`）后再继续
- **用户提前点到要复用 Promise**：手动插队 `preload(key)` 复用正在飞的同一个 Promise，不重复发请求，失败后清理缓存允许重试
- **省流和弱网跳过**：Web 端如果 `navigator.connection?.saveData === true`（用户开了省流量/低数据模式）或 `effectiveType` 是 `slow-2g / 2g / 3g`，跳过后台自动预热（注意 Safari / Firefox 可能无 `navigator.connection`，需可选链兼容）
- **集中收口**：把所有懒组件定义和预热顺序收在一个模块里管

参考实现（[@jl-org/tool scheduler](https://github.com/beixiyo/jl-tool/tree/master/src/tools/scheduler)）：包含空闲回调与弱网/省流判断（`scheduleBrowserIdleTask`、`isConstrainedNetwork`）以及双感知单并发预加载器（`createModulePreloadScheduler`）

## 3. 避免“预热完了点开还闪 fallback”

标准 `React.lazy` 第一次渲染时，即使底层 Promise 早已 resolved，仍会先抛一次挂起并触发 `<Suspense>` fallback（容易出现骨架屏闪烁或短时延迟）。

写可预热懒组件包装层时：
1. `preload()` 拿到真实组件后存到模块变量 `resolved`，以后新挂载实例直接同步渲染它，跳过 `React.lazy`
2. 用 `useRef` 固定本次挂载走的分支（已预热走真实组件，未预热走 `LazyComp`），防止在包装层/不同框架实现下中途切换渲染分支带来意外行为

```tsx
const directRef = useRef<ComponentType | null | undefined>(undefined)
if (directRef.current === undefined) {
  directRef.current = resolved // 首次渲染时定死本次挂载走的分支
}
const Comp = directRef.current ?? LazyComp
return createElement(Comp, props)
```

参考实现（[react-tool LazyMount](https://github.com/beixiyo/react-tool/tree/main/packages/comps/src/components/LazyMount)）：包含 `lazyPreload` 预热懒加载与 `LazyMount` 首次触发挂载门控

## 4. 拆出轻宿主后的事件坑

把全局拖放、快捷键等监听拆到轻宿主里后，注意检查它和页面里其他全局监听的冒泡与注册顺序。如果两个监听都挂在 `window` 上，先注册的调用 `preventDefault()` 会影响后注册的判断；需要早于兜底监听收到事件时，可挂在更内层节点（如 `document.documentElement`）
