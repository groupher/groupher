import base from './base'
import dashboard from './dashboard'
import landing from './landing'
import logger from './logger'
import main from './main'
import passport from './passport'

export default {
  ...logger,
  ...base,
  ...dashboard,
  ...passport,
  ...main,
  ...landing,
}
