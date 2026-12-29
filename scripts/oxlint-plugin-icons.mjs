import { analyzeReactIcons, isIconToolSource } from '../frontend/icons/scripts/react-icons.mjs'
import { parseSource } from '../frontend/icons/scripts/usage-ast.mjs'

const rule = {
  meta: {
    type: 'problem',
    docs: { description: 'Use static Icon and Logo namespace members.' },
  },
  create(context) {
    return {
      Program() {
        const file = context.filename.replaceAll('\\', '/')
        const code = context.sourceCode.text
        if (isIconToolSource(file) || !code.includes('@groupher/icons/')) return
        for (const { node, rule, detail } of analyzeReactIcons(parseSource(code, file))
          .violations) {
          const { start, end } = node.loc
          context.report({ loc: { start, end }, message: `${rule}: ${detail}` })
        }
      },
    }
  },
}

export default {
  meta: { name: 'groupher-icons' },
  rules: { 'namespace-imports': rule },
}
