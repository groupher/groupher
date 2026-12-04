---
name: seed
description: 使用 pnpm seed，通过托管应用准备和清理本地开发用户、社区、管理员权限、文章、测试场景及首页内容。
---

# 本地开发测试数据

以被测 checkout 中的 [seed README](../../../backend/api/dev/seed/README.md) 为准。其中列出了前置条件、所有受支持操作的可执行示例，以及 JSON 结果的格式约定。

| 任务                                     | 示例                                                                             |
| ---------------------------------------- | -------------------------------------------------------------------------------- |
| 创建或列出本地测试用户，并为其创建社区   | [账号与社区](../../../backend/api/dev/seed/README.md#账号与社区)                 |
| 发出或接受管理员邀请、更改权限或移除成员 | [管理员邀请与权限](../../../backend/api/dev/seed/README.md#管理员邀请与权限)     |
| 为指定所有者准备草稿或已发布的 Post      | [创建文章](../../../backend/api/dev/seed/README.md#创建文章)                     |
| 在文章下发表评论或回复评论               | [评论与回复](../../../backend/api/dev/seed/README.md#评论与回复)                 |
| 归档本轮运行创建的社区、预览或执行清理   | [归档与清理](../../../backend/api/dev/seed/README.md#归档与清理)                 |
| 准备编辑主题所需的权限或管理员邀请场景   | [典型测试用例](../../../backend/api/dev/seed/README.md#典型测试-case)            |
| 准备长期保留的本地开发首页内容           | [常驻首页](../../../backend/api/dev/seed/README.md#常驻-home)                    |
| 排查已发送但提交结果待确认的文章         | [文章恢复与隔离测试](../../../backend/api/dev/seed/README.md#文章恢复与隔离测试) |

浏览器会话、UI 操作、共同作者授权，以及旧版本上可用的命令，见目标版本的[本地测试用户手册](../../../docs/auth/local-test-users.md)。验证不同环境的登录隔离时，按[同一浏览器配置文件的验证步骤](../grstack/SKILL.md#reproduce-at-the-reported-entry-point)操作。清理涉及数据库、worktree 或运行环境交接时，使用[测试资源清理流程](../grstack/references/test-cleanup.md)。
