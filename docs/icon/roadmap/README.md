# 图标体系演进

> 状态：current

[当前实现与分支判断](../README.md) · [首轮冻结基线](https://github.com/groupher/groupher/blob/bde94398ade4c1b1cd7d8c613c20389484c24c5e/docs/icon/roadmap/baseline.md)

| 要解决的问题                                    | 阅读入口                                                                       |
| ----------------------------------------------- | ------------------------------------------------------------------------------ |
| 最终交付什么，哪些约束必须通过                  | [长期目标与验收](target.md)                                                    |
| 目录怎么组织，React、Lit 和静态资源如何共享图形 | [架构与组件契约](architecture.md)                                              |
| 如何生成、构建、按需转换、发布、测量和回滚      | [构建与实施](implementation.md)                                                |
| 如何查重、归类、增删移动和处理并发              | [维护决策](authoring.md)与[项目 Skill](../../../.agents/skills/icons/SKILL.md) |
| 如何交给其他 Agent                              | [复审与实施任务](handoff.md)                                                   |

目标与现状分开验收。每次切换接口时同步更新模块入口、包与 Gallery README、复制示例、Skill 和 CI。归档测量结果保留原 SHA 和测试范围。
