# TASK-01：额度刷新只使用静默来源

- Issue: #39
- Status: done
- Depends on: none
- Test: AntigravityNativeQuotaTests、NativeQuotaStoreTests、AntigravityStoreTests 及完整 macOS 测试

## 验收标准

- [x] 额度查询无法发起 CLI 交互授权，主动登录入口可用。
- [x] 启动、定时和打开面板时，失败保留已有读数，重复刷新不会打开登录页。

## 执行结果

- Outcome: passed
- 2026-12-10 本机服务层 swiftc 类型检查通过。用 SwiftPM 加载本次服务层源码，运行 14 个 Swift 测试，覆盖断网、模拟隔夜唤醒、连续刷新、缓存、账号授权失效和云端读数。Python 合约测试通过 30 个。完整应用构建和 Xcode 测试交给 PR 的 macOS CI。
- 首轮 Xcode CI 通过授权回归，额度条图像测试在首帧仅测得 12 px。修正测试窗口的外观、参考帧等待与活动卡片蓝色底纹的取色条件。保留初始宽度、动画中间帧和最终宽度断言。
