# TASK-04：移除桌面和 Tools 额度查询，保留身份识别和切换，提示过期状态

- Issue: #43
- Status: done
- Depends on: TASK-03
- Test: NativeDesktopWindowTests

## 任务范围
移除桌面和 Tools 额度查询，保留身份识别和切换，提示过期状态

## 验收标准
- [x] 移除桌面和 Tools 额度查询，保留身份识别和切换，提示过期状态

## 实现注意事项
- 凭证仅本机使用，不纳入提交。

## 验证方式
- Command: 本机采用临时 SwiftPM 目标执行 swift test（Command Line Tools，排除资源和 App 入口），执行 NativeDesktopWindowTests
- Expected: 相关测试通过

## 执行结果
- Outcome: passed
- Notes: 移除桌面与 Tools 额度查询，仅保留身份识别、切号与任务关联。补充缓存时间及文档。

### 当前阻塞
无。

### 验证记录
SwiftPM 面板、凭证、刷新等 19 组执行 80 项通过，需单独桌面夹具的 AX 操作测试未启用。
