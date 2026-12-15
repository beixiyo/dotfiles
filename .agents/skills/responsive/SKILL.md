---
name: responsive
description: >-
  设计、实现或排查网页在不同屏宽下的布局、断点和移动端适配时使用；
  不用于 Vue 等框架的响应式数据、原生移动应用或仅提到 mobile 的任务
---

## 先写窄屏布局

- 默认 mobile-first：无前缀样式适用于所有宽度，屏幕更宽时再用 `min-width` 覆盖差异。`sm:` 从第一个默认断点开始生效，不代表手机专用
- 只在内容需要重新排布时加断点，不必逐档写。仅限窄屏的差异可用 `max-*`；以桌面为主且已有 desktop-first 约定的项目，沿用现有方向
- Tailwind 默认断点：`sm` 640、`md` 768、`lg` 1024、`xl` 1280、`2xl` 1536 px（按 16px 换算）。项目自定义时以实际配置为准

```html
<!-- 移动端: 单列 → sm: 双列 → lg: 三列 → xl: 四列 -->
<div class="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4">
  ...
</div>
```

## 常见适配模式

### 布局结构变化

```html
<!-- 移动端纵向堆叠 → 桌面端横向排列 -->
<div class="flex flex-col lg:flex-row">
  <aside class="w-full lg:w-64 shrink-0">...</aside>
  <main class="flex-1 min-w-0">...</main>
</div>
```

### 显示 / 隐藏

```html
<!-- 移动端汉堡菜单，桌面端侧边栏 -->
<nav class="hidden lg:block">桌面导航</nav>
<button class="lg:hidden">菜单图标</button>
```

### 间距与字号

```html
<!-- 移动端紧凑 → 桌面端宽松 -->
<section class="px-4 py-6 md:px-8 md:py-10 lg:px-16">
  <h1 class="text-2xl md:text-3xl lg:text-4xl">...</h1>
</section>
```

## 验证断点

- 检查最窄支持宽度和实际使用的断点两侧，尤其是导航切换、长文本和触摸目标
- 页面出现意外横向滚动时，先定位撑宽容器的子项，不用全局 `overflow-x-hidden` 掩盖问题。表格等确需横向滚动时，让内容区单独滚动
