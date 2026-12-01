---
name: module-docs
description: Maintain Groupher module documentation when ownership, public usage or behavior changes, when consolidating versioned designs, or when connecting an issue or idea to implementation decisions.
---

# Module documentation

Start with the [repository documentation convention](../../../docs/README.md#模块文档). Find the module's current README and the closest working caller. Use CodeGraph for the entry point and consumers, then check the relevant tests. If implementation and guidance disagree, distinguish observed behavior from the intended contract before updating either claim.

Write for someone making the next change. Explain the owner, a real read or write path, what existing capability to reuse and how to verify the result. Link examples to their source. Put independently useful detail behind a semantic link. Check local implementation, deployment and outstanding acceptance separately when they affect usage. [Gate example](../../../docs/feature/gate/README.md)

When consolidating versions, extract still-valid decisions into the current guide before moving the records. Rebase relative links inside moved documents and check inbound links, skill instructions and path-based checks. Current guidance should reach the current contract directly.

Keep the original issue or idea reachable. Link it to its decision, implementation or fix and add a return link explaining the relationship. Shared decisions may serve several modules. Update the relevant README when behavior lands, then record the outcome at the originating entry. Tests and a PR can fully document a routine fix.

To accept a guide, start at its README with one concrete change. Follow current links to the caller, the owning API, the affected readers or writers, and a test whose assertion would catch the change. A health check covers health only. If reaching the contract requires opening a roadmap, bring the missing usage back into the current guide. For a planned module, identify its open decisions and existing integration points. Check moved filenames, section anchors and path-based CI rules, then run the applicable [documentation checks](../../../docs/infra/tooling/validation.md).
