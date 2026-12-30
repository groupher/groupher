import { createContext } from 'react'

export const PublicMirrorContext = createContext<ReadonlySet<string>>(new Set())
