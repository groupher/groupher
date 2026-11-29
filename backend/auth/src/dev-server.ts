/**
 * Hub-managed development entrypoint; never used by build/start or the Worker.
 *
 * Business position:
 *   Hub development environment -> local identity handler -> Auth app -> loopback listener
 */
import './env'
import { createApp } from './app'
import { localTestUserLogin, localTestUsersEnabled } from './local-test-users'
import { startAuthServer } from './node-server'

if (!localTestUsersEnabled(process.env)) {
  throw new Error('Development Auth requires the local Dev Hub.')
}
startAuthServer(createApp({ testLogin: localTestUserLogin() }), { hostname: '127.0.0.1' })
