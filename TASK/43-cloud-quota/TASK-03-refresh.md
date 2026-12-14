# TASK-03：单账号、批量、定时刷新互斥且失败不覆盖缓存

- Issue: #43
- Status: done
- Depends on: TASK-02
- Test: AntigravityStoreTests

## 任务范围
单账号、批量、定时刷新互斥且失败不覆盖缓存

## 验收标准
- [x] 单账号、批量、定时刷新互斥且失败不覆盖缓存

## 实现注意事项
- 凭证仅本机使用，不纳入提交。

## 验证方式
- Command: 本机采用临时 SwiftPM 目标执行 swift test（Command Line Tools，排除资源和 App 入口），执行 AntigravityStoreTests
- Expected: 相关测试通过

## 执行结果
- Outcome: passed
- Notes: 统一批量和单账号云端刷新，按账号保存失败原因，后台使用设置间隔。

### 当前阻塞
无。

### 验证记录
SwiftPM 4 组 29 项通过，覆盖无桌面、并发、重复请求、延迟响应和授权恢复。

候选版首次定时刷新间隔实测 59 秒。去除定时器内部的第二次节流，保留面板去重。模拟 29.8 秒触发的回归测试及相关 22 项通过。
