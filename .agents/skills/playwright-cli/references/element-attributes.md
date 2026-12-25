# 读取元素属性

快照看角色和名称；查 `data-*`、当前值或计算样式用 `eval`，把 `ref` 放在函数后面

```bash
playwright-cli -s=notes-check snapshot
playwright-cli -s=notes-check eval 'el => ({
  id: el.id,
  testId: el.getAttribute("data-testid"),
  display: getComputedStyle(el).display
})' e5

playwright-cli -s=notes-check eval 'el => el.value' e4
```

- `getAttribute('value')` 读的是属性，不一定等于输入框当前值。比较表单状态时读 `value` 或 `checked`
- `display` 不能证明元素可点击。怀疑遮挡或布局问题时，对照截图和真实点击结果
- 只读所需字段，不输出密码或整页内容
