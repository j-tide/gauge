# TASK-05：三个真实账号校验、正式导入和全量回归

- Issue: #43
- Status: done
- Depends on: TASK-04
- Test: codexBarTests

## 任务范围
三个真实账号校验、正式导入和全量回归

## 验收标准
- [x] 三个真实账号校验、正式导入和全量回归

## 实现注意事项
- 凭证仅本机使用，不纳入提交。

## 验证方式
- Command: 本机采用临时 SwiftPM 目标执行 swift test（Command Line Tools，排除资源和 App 入口），执行 codexBarTests
- Expected: 相关测试通过

## 执行结果
- Outcome: passed
- Notes: 按授权导入三个已核验账号。新增显式启用的隔离云端测试，强制续期并重新读取磁盘。

### 当前阻塞
无。

### 验证记录
GAUGE_TEST_LIVE_CLOUD_QUOTA=1 临时 SwiftPM 25 组 111 项通过，包含真实续期。python3 -m unittest discover -s tests 共 30 项通过。XCTest 和完整构建交由 CI。
