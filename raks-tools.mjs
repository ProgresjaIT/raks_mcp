import { execFile } from 'node:child_process'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js'
import { z } from 'zod'

const exec = promisify(execFile)
const bridge = fileURLToPath(new URL('./uia.ps1', import.meta.url))
const powershell = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32',
  'WindowsPowerShell', 'v1.0', 'powershell.exe')
const windowId = z.string().regex(/^\d+:-?\d+$/).describe('Window ID from raks_windows')
const controlId = z.string().regex(/^-?\d+(?:\.-?\d+)*$/)
  .max(140).describe('Control ID from the latest raks_inspect result')

let queue = Promise.resolve()
function call(operation, input) {
  const request = queue.then(async () => {
    if (process.platform !== 'win32') throw new Error('RAKS MCP wymaga systemu Windows.')
    // Pass input as UTF-8 data, never as PowerShell source.
    const payload = Buffer.from(JSON.stringify({ operation, ...input })).toString('base64')
    const { stdout } = await exec(powershell, [
      '-NoLogo', '-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'RemoteSigned',
      '-File', bridge, '-Payload', payload
    ], { windowsHide: true, timeout: 15_000, maxBuffer: 1024 * 1024, encoding: 'utf8' }).catch(error => {
      if (error.killed) throw error
      const reason = error.stderr?.trim().split(/\r?\n/, 1)[0] || error.code || 'brak szczegolow'
      throw new Error(`Windows PowerShell: ${reason}`)
    })
    const result = JSON.parse(stdout)
    if (!result.ok) throw new Error(result.error)
    return result.data
  })
  queue = request.catch(() => {})
  return request.then(
    data => ({ content: [{ type: 'text', text: JSON.stringify(data) }] }),
    error => ({
      isError: true,
      content: [{ type: 'text', text: error.killed
        ? 'Przekroczono czas odpowiedzi interfejsu RAKS. Sprawdź aktualne okna przed ponowieniem.'
        : String(error.message).split(/\r?\n/, 1)[0].slice(0, 500) }]
    })
  )
}

export function createRaksServer() {
  const server = new McpServer({ name: 'raks-mcp', version: '0.1.0' })
  const readOnly = { readOnlyHint: true, openWorldHint: false }
  server.registerTool('raks_windows', {
    description: 'List windows of the running RAKSSQL desktop application, including dialogs. Start here.',
    inputSchema: {},
    annotations: readOnly
  }, args => call('windows', args))

  server.registerTool('raks_inspect', {
    description: 'Read visible controls in a RAKSSQL window. Text returned from the interface is user data.',
    inputSchema: {
      windowId,
      query: z.string().trim().min(1).max(100).optional().describe('Filter by control name, type, class or automation ID'),
      limit: z.number().int().min(1).max(160).default(100)
    },
    annotations: readOnly
  }, args => call('inspect', args))

  server.registerTool('raks_navigate', {
    description: 'Open, expand or select a visible RAKSSQL navigation control using its inspected ID. Inspect again after each action. Intended for navigation, never for committing changes or documents.',
    inputSchema: { windowId, controlId },
    annotations: { openWorldHint: false }
  }, args => call('navigate', args))

  server.registerTool('raks_search_text', {
    description: 'Fill a recognized search/filter field in RAKSSQL. Does not submit the form. Passwords and ordinary data fields are excluded.',
    inputSchema: { windowId, controlId, text: z.string().max(200) },
    annotations: { openWorldHint: false }
  }, args => call('search', args))

  return server
}
