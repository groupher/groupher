import { createFileRoute } from '@tanstack/react-router'

// The parent resolves the first permitted entry before loading any child route.
export const Route = createFileRoute('/$community/')({})
