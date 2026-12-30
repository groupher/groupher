# SDK GraphQL 操作

每个 `.gql` 文件包含一条可执行的 GraphQL 操作。正式调用方使用 [`@groupher/api-sdk`](../README.md)，由宿主提供 endpoint、传输实现和每次调用的用户凭据；SDK 发送这里列出的文件内容和 variables。

| 目录         | 操作                                 | 请求入口                                   |
| ------------ | ------------------------------------ | ------------------------------------------ |
| `community/` | 建社区、申请归档                     | Phoenix GraphQL，携带用户 Bearer           |
| `admin/`     | 发起邀请、接受、替换权限、移除成员   | 同上                                       |
| `user/`      | 读取当前用户                         | 同上                                       |
| `import/`    | 创建、查询、选目标、确认、取消、重试 | Phoenix GraphQL，携带登录用户 Bearer       |
| `article/`   | 创建草稿、创建并发布、查询工作副本   | 写入由 Publisher 执行；查询携带用户 Bearer |
| `comment/`   | 写评论、回复                         | Publisher                                  |

文章和评论的调用方把用户 Bearer 和 Markdown 交给 Community 的 `/api/content/publish`。Publisher 转换正文，携带自己的服务凭据和委托用户凭据执行这里的文档。

Dev Hub 通过本地账本把别名、邀请 key、成员和版本解析为业务 variables。然后 CLI 把用户 Bearer 和正式 mutation 发送到 Phoenix 的 `/graphql`。对于已登记的社区或管理员命令，开发环境在 resolver 成功的同一数据库事务中记下业务结果和资源归属。普通客户端直接提供 variables 和用户凭据即可。创建测试用户、获取 token 和清理所用的本地操作见 [Dev Hub 本地操作](../dev/gql/README.md)，命令示例见 [seed 手册](../../dev/seed/README.md)。
