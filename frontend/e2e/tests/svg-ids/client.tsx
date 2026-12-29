import { hydrateRoot } from 'react-dom/client'

import Fixture from './Fixture'

const root = document.querySelector('#root')
if (!root) throw new Error('Missing SVG fixture root')
hydrateRoot(root, <Fixture />, { onRecoverableError: (error) => console.error(error) })
