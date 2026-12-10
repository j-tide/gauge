# TASK-01 静默刷新当前账号额度

- Issue: #41
- Status: done
- Depends on: none
- Test: AntigravityToolsQuotaTests、NativeQuotaStoreTests、AntigravityStoreTests、AntigravityCloudQuotaTests、NativeDesktopWindowTests。

## 验收标准

- [x] 面板、菜单、账号行和后台刷新只观察已有窗口，保留显式登录、切换入口。
- [x] 用户启用 Tools 查询后，模型页不可见时可以刷新当前桌面账号的额度，窗口焦点保持不变。
- [x] 读取失败保留原账号历史额度，授权失效提示手动处理。

## 执行结果

- Outcome: passed
- 2026-12-10，本机 CLI 和桌面账号不同；桌面上次登录身份与 Tools 的 classic 账号一致。使用用户允许的本机 Tools 5.0.4 管理接口，以账号 UUID 查询成功，两组额度均有服务端采样时间。
- 本机 Swift 服务测试通过，并单独运行 opt-in 的真实 Tools 测试。真实测试使用内存账号库，验证模型页无读数、目标账号匹配、采样时间新于请求起始秒和前台应用 PID 保持一致；没有切换实际账号或使实际凭证过期。
- 使用合成响应验证管理授权错误、账号授权错误、账号不匹配与服务端时间戳。Python 测试通过 30 项。完整 Xcode 工程和测试由 macOS CI 执行。
