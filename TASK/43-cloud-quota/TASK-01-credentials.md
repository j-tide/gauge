# TASK-01：直接验证 Refresh Token，保留 JSON 导入、授权及账号去重

- Issue: #43
- Status: done
- Depends on: none
- Test: AntigravityCredentialOAuthTests

## 任务范围
直接验证 Refresh Token，保留 JSON 导入、授权及账号去重

## 验收标准
- [x] 直接验证 Refresh Token，保留 JSON 导入、授权及账号去重

## 实现注意事项
- 凭证仅本机使用，不纳入提交。

## 验证方式
- Command: 本机采用临时 SwiftPM 目标执行 swift test（Command Line Tools，排除资源和 App 入口），执行 AntigravityCredentialOAuthTests
- Expected: 相关测试通过

## 执行结果
- Outcome: passed
- Notes: 直接续期后使用 Google UserInfo 核对邮箱，去重并保存已验证账号。

### 当前阻塞
无。

### 验证记录
Xcode 不可用，临时包排除预览宏、资源代码生成和 XCTest。6 项凭证测试及 3 账号隔离实测通过。
