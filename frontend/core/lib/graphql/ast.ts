import type { ASTNode, FieldNode, OperationDefinitionNode } from 'graphql'

/** Narrows any GraphQL AST node to an executable operation definition. */
export const isOperationDefinition = (node: ASTNode): node is OperationDefinitionNode =>
  node.kind === 'OperationDefinition'

/** Narrows any GraphQL AST node to a selected field. */
export const isField = (node: ASTNode): node is FieldNode => node.kind === 'Field'
