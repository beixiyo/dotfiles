# 从真实操作生成测试

## 复用项目夹具

登录、测试数据和清理由运行器提供时，[接入测试会话](playwright-tests.md)，不要另开空白浏览器。批量生成时让夹具为每个场景恢复独立起点

## 从快照提取定位方式

不熟悉流程时，可请用户[演示并录制操作代码](interaction.md#把用户操作录成代码)

```bash
playwright-cli -s=notes-check snapshot
playwright-cli -s=notes-check --raw generate-locator e5
```

`generate-locator` 可能只返回 `getByTestId('save-note')`，写入测试时补上 `page.` 或所属容器。不要把临时 `ref`、个人账号或一次性数据写进测试

## 手动补上结果断言

示例使用 `baseURL`。项目有自定义夹具时，从夹具入口导入 `test` 和 `expect`

```ts
import { expect, test } from '@playwright/test'

test('提交标题后显示保存成功', async ({ page }) => {
  await page.goto('/notes')
  await page.getByRole('textbox', { name: 'Title' }).fill('test-note')
  await page.getByRole('button', { name: 'Save' }).click()
  await expect(page.getByRole('heading')).toHaveText('Saved')
})
```

- 验证文字变化时，用不依赖目标文字的定位器。多个标题先限定结果区域，不用 `.first()` 掩盖歧义
- 输入框用 `toHaveValue`，复选框用 `toBeChecked`。只有角色、名称和层级本身是需求时才用 `toMatchAriaSnapshot`
- 验证持久化时，重新进入详情页或刷新列表，断言本次写入的值

用例失败时，[单步执行到失败动作前](playwright-tests.md#接入暂停中的测试)，对照快照检查定位器和夹具数据，不用当前页面输出覆盖预期
