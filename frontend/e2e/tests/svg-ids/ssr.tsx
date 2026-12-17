import { renderToString } from 'react-dom/server'

import Fixture from './Fixture'

export const html = renderToString(<Fixture />)
