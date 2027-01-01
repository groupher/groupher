import {
  clearArticleViewAck,
  clearArticleViewAcks,
  readArticleViewAck,
  writeArticleViewAck,
} from './viewAck'

describe('article view acknowledgements', () => {
  beforeEach(() => window.sessionStorage.clear())

  it('stores acknowledgements without event ids and clears them by article or account', () => {
    writeArticleViewAck('home:POST:42')

    expect(readArticleViewAck('home:POST:42')).toMatchObject({
      articleKey: 'home:POST:42',
    })
    expect(readArticleViewAck('home:POST:42')).not.toHaveProperty('eventId')
    writeArticleViewAck('home:POST:43')

    clearArticleViewAck('home:POST:42')

    expect(readArticleViewAck('home:POST:42')).toBeNull()
    expect(readArticleViewAck('home:POST:43')).not.toBeNull()
    writeArticleViewAck('home:POST:42')
    clearArticleViewAcks()

    expect(readArticleViewAck('home:POST:42')).toBeNull()
    expect(readArticleViewAck('home:POST:43')).toBeNull()
  })
})
