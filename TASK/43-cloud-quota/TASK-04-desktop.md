# TASK-04：移除桌面和 Tools 额度查询，保留身份识别和切换，提示过期状态

- Issue: #43
- Status: planned
- Depends on: TASK-03
- Test: NativeDesktopWindowTests

## 任务范围
移除桌面和 Tools 额度查询，保留身份识别和切换，提示过期状态

## 验收标准
- [ ] 移除桌面和 Tools 额度查询，保留身份识别和切换，提示过期状态

## 实现注意事项
- 凭证仅本机使用，不纳入提交。

## 验证方式
- Command: xcodebuild test -scheme codexBar -destination 'platform=macOS' -parallel-testing-enabled NO，执行 NativeDesktopWindowTests
- Expected: 相关测试通过

## 执行结果
- Outcome: pending
- Notes: 尚未执行。

### 当前阻塞
无。

### 验证记录
尚未执行。
