# TASK-02：云端分组与模型读取、续期和异常处理

- Issue: #43
- Status: done
- Depends on: TASK-01
- Test: AntigravityCloudQuotaTests

## 任务范围
云端分组与模型读取、续期和异常处理

## 验收标准
- [x] 云端分组与模型读取、续期和异常处理

## 实现注意事项
- 凭证仅本机使用，不纳入提交。

## 验证方式
- Command: 本机采用临时 SwiftPM 目标执行 swift test（Command Line Tools，排除资源和 App 入口），执行 AntigravityCloudQuotaTests
- Expected: 相关测试通过

## 执行结果
- Outcome: passed
- Notes: 区分限流、客户端配置错误和失效凭证，拒绝空读数。

### 当前阻塞
无。

### 验证记录
SwiftPM 显式指定 Testing 插件后 10 项云端测试通过。

正式库重新加载时发现模型推算可能缺少 5h 窗口。新增分组服务 503 回归，确认保留完整快照及原时间；SwiftPM 111 项通过，包括真实账号强制续期。
