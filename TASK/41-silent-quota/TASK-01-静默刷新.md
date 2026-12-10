# TASK-01 静默刷新当前账号额度

- Issue: #41
- Status: blocked
- Depends on: none
- Test: NativeQuotaStoreTests、AntigravityStoreTests、AntigravityCloudQuotaTests、NativeDesktopWindowTests 及本机真实账号验证。

## 验收标准

- [x] 面板、菜单、账号行和后台刷新只观察已有窗口，保留登录、切换入口。
- [ ] 已登录桌面停在聊天页时，获取同一账号的新额度。
- [ ] 桌面会话失效时提示主动授权，保留原账号历史额度。

## 执行结果

- Outcome: partial
- 2026-12-10：以本机无终端方式调用 agy，返回两组额度，但结果没有账号身份。当前 CLI 和桌面登录身份不同，不能将其读数写给桌面账号。
- 本机服务层 Swift Testing 回归通过，另有真实 AX 窗口测试须配置独立测试窗口。Python 测试通过 30 项。完整 Xcode 工程测试等待 CI，本机只有 Command Line Tools。

### 当前阻塞

本机 Tools 的按账号查询接口要求管理授权。待确认查询权限后验证真实新读数和过期响应。
