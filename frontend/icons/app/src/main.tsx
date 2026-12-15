import { createRoot } from 'react-dom/client'

import App from './App'

import './styles.css'

const root = document.querySelector('#root')
if (!root) throw new Error('Missing Gallery root')
createRoot(root).render(<App />)
