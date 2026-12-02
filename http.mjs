import { timingSafeEqual } from 'node:crypto'
import { once } from 'node:events'
import { createServer } from 'node:http'
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js'
import { createRaksServer } from './raks-tools.mjs'

export async function listenForMcp({ port, token, remoteBind }) {
  if (!/^[A-Za-z0-9_-]{32,128}$/.test(token ?? '')) {
    throw new Error('Provide a 32–128 character RAKS MCP token (letters, digits, _ or -).')
  }

  const allowedHosts = new Set(['127.0.0.1', 'localhost', remoteBind])
  const expected = Buffer.from('Bearer ' + token)
  const http = createServer(async (req, res) => {
    const host = /^(localhost|[\d.]+)(?::\d+)?$/i.exec(req.headers.host ?? '')?.[1].toLowerCase()
    if (!allowedHosts.has(host) || req.headers.origin !== undefined) {
      res.writeHead(403).end()
      return
    }
    if (req.url !== '/mcp') {
      res.writeHead(404).end()
      return
    }
    const provided = Buffer.from(req.headers.authorization ?? '')
    if (provided.length !== expected.length || !timingSafeEqual(provided, expected)) {
      res.writeHead(401, { 'WWW-Authenticate': 'Bearer realm="raks-mcp"' }).end()
      return
    }
    if (req.method !== 'POST') {
      res.writeHead(405, { Allow: 'POST' }).end()
      return
    }

    const server = createRaksServer()
    const transport = new StreamableHTTPServerTransport({
      sessionIdGenerator: undefined,
      enableJsonResponse: true
    })
    res.once('close', () => { void server.close().catch(() => {}) })
    try {
      await server.connect(transport)
      await transport.handleRequest(req, res)
    } catch {
      if (!res.headersSent) res.writeHead(500).end()
      else res.end()
    }
  })
  http.listen(port, '127.0.0.1')
  await once(http, 'listening')
  return http
}
