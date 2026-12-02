import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { listenForMcp } from './http.mjs'

const [ssh, sshHost, sshUser, sshPort, remoteBind, remotePort, identityFile] = process.argv.slice(2)
const token = process.env.RAKS_MCP_TOKEN
delete process.env.RAKS_MCP_TOKEN

try {
  const local = await listenForMcp({ port: 0, token, remoteBind })
  const { port } = local.address()
  const args = [
    '-N', '-T', '-p', sshPort, '-l', sshUser,
    '-o', 'BatchMode=yes',
    '-o', 'StrictHostKeyChecking=yes',
    '-o', 'ExitOnForwardFailure=yes',
    '-o', 'ConnectTimeout=15',
    '-o', 'ServerAliveInterval=30',
    '-o', 'ServerAliveCountMax=3',
    '-R', `${remoteBind}:${remotePort}:127.0.0.1:${port}`
  ]
  if (identityFile) args.push('-i', identityFile, '-o', 'IdentitiesOnly=yes')
  args.push(sshHost)

  let child
  let stopping = false
  function stop() {
    stopping = true
    child?.kill()
    local.close()
    local.closeAllConnections()
  }
  process.once('SIGINT', stop)
  process.once('SIGTERM', stop)
  try {
    console.error(`MCP URL po zestawieniu tunelu: http://${remoteBind}:${remotePort}/mcp`)
    console.error('Pozostaw to okno otwarte. Ctrl+C zamyka tunel i MCP.')
    child = spawn(ssh, args, { stdio: 'inherit' })
    const [code, signal] = await once(child, 'close')
    if (!stopping) {
      console.error(`Polaczenie SSH zakonczone: ${code ?? signal}.`)
      process.exitCode = code ?? 1
    }
  } finally {
    local.close()
    local.closeAllConnections()
    process.off('SIGINT', stop)
    process.off('SIGTERM', stop)
  }
} catch (error) {
  console.error(error.message)
  process.exitCode = 1
}
