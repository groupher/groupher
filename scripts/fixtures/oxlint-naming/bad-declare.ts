declare function kind_reader(): void

declare class DeclaredExample {
  kind: string

  method(targetKind: string): void
}

class ParameterProperty {
  constructor(public kind: string) {}
}

const { kind: type } = readValue
const { kind } = readValue

class NormalMethod {
  method(targetKind: string) {}
}
