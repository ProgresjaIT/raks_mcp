import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js'
import { createRaksServer } from './raks-tools.mjs'

await createRaksServer().connect(new StdioServerTransport())
