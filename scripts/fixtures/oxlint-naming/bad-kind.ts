type TArticleKind = { kind: string; targetKind: number }
const kind = 1
const KIND_LABEL = { kind: "x" } as const
const quoted = { "quoted-kind": 1 }
class Example { kind = 1 }
enum ExampleEnum { kind = "kind" }
interface ExampleInterface { kind: string }
