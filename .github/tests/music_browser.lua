-- Run from the app directory with luajit .github/tests/music_browser.lua.
-- No account, settings file, network, or running game required.
local function noop() end
local requests = {}
local function capture(method, url, headers, body, done)
  requests[#requests + 1] = { method = method, url = url, headers = headers, body = body, done = done }
end
local function take(method, fragment)
  local r = table.remove(requests, 1)
  assert(r, 'Missing request for '..fragment)
  assert(r.method == method and r.url:find(fragment, 1, true), r.method..' '..r.url..' expected '..method..' '..fragment)
  return function(status, data)
    r.done(nil, { status = status, body = data or '' })
  end, r
end
local function reply(method, fragment, status, data)
  local finish, req = take(method, fragment)
  finish(status, data)
  return req
end
local function idle()
  assert(#requests == 0, requests[1] and requests[1].url)
end

web = { request = capture, post = function(...) capture('POST', ...) end }
JSON = { parse = function(data) assert(type(data) == 'table') return data end }
package.loaded.auth = {}
package.loaded.ui_util = {}
local sim = { frame = 0 }
ac = {
  FolderID = {}, INIFormat = {}, INIConfig = {load = noop}, getFolder = function() return '.' end,
  getSim = function() return sim end, storage = function(t) return t end,
  log = noop, debug = noop, onSharedEvent = noop, error = error,
}
local color = {}
setmetatable(color, { __mul = function() return color end })
rgbm = function() return color end
vec2 = function(x, y) return { x = x, y = y } end
math.clamp = function(v, a, b) return math.min(math.max(v, a), b) end
setTimeout = noop
script = {}
local tab, click, input
local drawn = {}
local function button(id)
  drawn[id] = true
  if id == click then click = nil return true end
  return false
end
ui = setmetatable({
  Icons = {}, StyleColor = {}, TabItemFlags = { None = 0, SetSelected = 1 },
  InputTextFlags = { Placeholder = 1, ClearButton = 2 }, SelectableFlags = {}, Alignment = {}, MouseButton = {},
  getCursor = function() return vec2(0, 0) end,
  availableSpaceX = function() return 620 end, availableSpaceY = function() return 340 end,
  tabBar = function(_, fn) fn() end,
  tabItem = function(name, flags, fn)
    if flags == 1 then tab = name end
    if tab == name then (fn or flags)() end
  end,
  childWindow = function(_, _, _, fn) fn() end,
  inputText = function(_, val)
    if input then local result = input input = nil return result, true, true end
    return val, false, false
  end,
  selectable = button, button = button,
  dwriteDrawTextClipped = function(s) drawn[s] = true end,
}, {__index = function() return noop end})
local function frame(name, action, query)
  tab, click, input = name, action, query
  drawn = {}
  sim.frame = sim.frame + 1
  script.windowPlaylists(0.01)
  assert(not click, 'Missing button '..tostring(click))
end

local s = require('spotify')
local auth = s.getOauthConfig()
local function login()
  auth.accessToken, auth.refreshToken, auth.tokenExpiry = 'test', 'refresh', os.time() + 3600
  auth.clientId, auth.clientSecret = 'example', 'example'
end
login()
assert(s.generateAuthUrl():find('user-read-recently-played', 1, true))
local track = { type = 'track', id = 'a', name = 'Track A', uri = 'spotify:track:a',
  artists = {{name = 'One'}, {name = 'Two'}}, album = {images = {{url = 'cover'}}} }
local playlist = { type = 'playlist', id = 'p', name = 'Public', items = {total = 3}, owner = {id = 'another'} }
local other = { type = 'track', id = 'b', name = 'Track B' }

-- Real window callbacks with simulated CSP input and asynchronous responses.
dofile('spotify_nowplaying.lua')
frame('Playlists')
reply('GET', '/me/player?', 204)
reply('GET', '/me/playlists?', 200, {items = {playlist, {id = 'old', tracks = {total = 7}}}})
assert(s.playlists.items[1].isLikedSongs and s.playlists.items[2].trackCount == 3 and s.playlists.items[3].trackCount == 7)
frame('Playlists', '##playlist_p')
reply('GET', '/playlists/p/items?', 200, {items = {{item = track}, {}}, total = 3})
frame('Playlists', 'Load more (2/3)')
reply('GET', 'offset=2', 200, {items = {{track = other}}, total = 3})
assert(s.playlistTracks.items[2].position == 2)
frame('Playlists', '##song_playlist0')
reply('PUT', '/shuffle?state=false', 204)
local play = reply('PUT', '/me/player/play', 204)
assert(play.body:find('"context_uri":"spotify:playlist:p"', 1, true) and play.body:find(track.uri, 1, true))
frame('Playlists', '##playlist_'..s.LIKED_SONGS_ID)
reply('GET', '/me/tracks?limit=', 200, {items = {{track = track}, {track = other}}})
frame('Playlists', '##song_playlist0')
reply('PUT', '/shuffle?', 204)
assert(reply('PUT', '/player/play', 204).body:find('["spotify:track:a","spotify:track:b"]', 1, true))
idle()

frame('Search', nil, ' A & B ')
local query = reply('GET', '/search?q=A%20%26%20B', 200, {
  best_match = {items = {track}}, tracks = {items = {track, other}, total = 12},
  playlists = {items = {[2] = playlist}}, artists = {items = {{name = 'One', id = 'one'}}},
  albums = {items = {{name = 'Album', id = 'album'}}},
})
assert(query.url:find('best_match=true', 1, true))
assert(#s.search.items == 5 and s.search.hasMore)
frame('Search', '+##queue_best0')
assert(drawn['BEST MATCH'] and drawn['ALBUMS'] and drawn['ARTISTS'] and drawn['PLAYLISTS'])
reply('POST', '/queue?uri=spotify%3Atrack%3Aa', 204)
frame('Search', '##context_4')
assert(reply('PUT', '/player/play', 204).body:find('spotify:album:album', 1, true))
frame('Search', 'Open##playlist_3')
reply('GET', '/playlists/p/items?', 200, {items = {{item = other}}})
frame('Search')
assert(tab == 'Playlists' and drawn['Track B'])
frame('Search', 'Next')
reply('GET', 'offset=10', 200, {tracks = {items = {other}}})
frame('Search', 'Previous')
reply('GET', 'offset=0', 400)
local fallback = reply('GET', 'offset=0', 200, {tracks = {items = {track}}})
assert(not fallback.url:find('best_match', 1, true))
frame('Search', '##song_search0')
assert(reply('PUT', '/player/play', 404).body:find('["spotify:track:a"]', 1, true))
reply('GET', '/player/devices', 200, {devices = {{id = 'restricted', is_restricted = true}, {id = 'pc'}}})
reply('PUT', '/play?device_id=pc', 204)
idle()

frame('Queue')
reply('GET', '/me/player/queue', 200, {currently_playing = track, queue = {other, {name = 'Podcast', type = 'episode'}}})
frame('Queue')
assert(drawn['NOW PLAYING'] and drawn['UP NEXT'] and drawn['Track B'] and drawn.Podcast)
frame('Recently Played')
reply('GET', '/recently-played?limit=50', 403)
assert(s.recent.error:find('Clear Authentication', 1, true))
frame('Recently Played', 'Refresh')
reply('GET', '/recently-played?', 200, {items = {{track = track, played_at = '2026-03-01T01:02:03Z'}}})
frame('Recently Played', '##song_recent0')
assert(drawn['One, Two  -  2026-03-01 01:02 UTC'])
reply('PUT', '/player/play', 204)
idle()

-- Legacy endpoints are learned per operation. Failed writes never change the heart.
s.playbackState.trackId = 'a'
s.checkIsLiked('a')
reply('GET', '/me/library/contains?uris=spotify%3Atrack%3Aa', 404)
reply('GET', '/me/tracks/contains?ids=a', 200, {true})
assert(s.playbackState.isLiked)
s.checkIsLiked('a')
reply('GET', '/me/tracks/contains?ids=a', 200, {false})
assert(not s.playbackState.isLiked)
s.likeTrack()
reply('PUT', '/me/library?uris=spotify%3Atrack%3Aa', 429)
assert(not s.playbackState.isLiked)
idle()
s.likeTrack()
reply('PUT', '/me/library?', 405)
reply('PUT', '/me/tracks?ids=a', 200)
s.unlikeTrack()
reply('DELETE', '/me/library?', 500)
assert(s.playbackState.isLiked)
idle()
s.unlikeTrack()
reply('DELETE', '/me/library?', 204)
assert(not s.playbackState.isLiked)
s.GetPlaylistTracks('older')
reply('GET', '/older/items?', 404)
reply('GET', '/older/tracks?', 200, {items = {{track = track}}})
assert(s.playlistTracks.items[1].trackId == 'a')
s.GetPlaylistTracks('older')
reply('GET', '/older/tracks?', 200, {items = {{track = track}}})

-- Late responses, auth retries, malformed data and account isolation.
s.Search('first')
local late = take('GET', 'q=first')
s.Search('second')
reply('GET', 'q=second', 200, {tracks = {items = {other}}})
late(200, {tracks = {items = {track}}})
assert(s.search.items[1].trackId == 'b')
s.GetQueue()
reply('GET', '/queue', 401)
s.GetRecentlyPlayed()
reply('POST', '/api/token', 200, {access_token = 'new', refresh_token = 'rotated'})
reply('GET', '/recently-played', 401)
assert(reply('GET', '/queue', 401).headers.Authorization == 'Bearer new')
assert(auth.refreshToken == 'rotated' and s.queue.error ~= '')
assert(reply('GET', '/recently-played', 200, 'broken data').headers.Authorization == 'Bearer new')
assert(s.recent.error ~= '')
s.GetQueue()
local oldQueue = take('GET', '/queue')
s.clearAuthentication()
login()
oldQueue(200, {queue = {track}})
assert(#s.queue.items == 0 and not s.queue.loaded and not s.search.query)
s.checkIsLiked('a')
reply('GET', '/me/library/contains?', 200, {false})
idle()

-- A denied playlist must not change routes for unrelated playlists.
s.GetPlaylistTracks('editorial')
reply('GET', '/editorial/items?', 404)
reply('GET', '/editorial/tracks?', 403)
assert(s.playlistTracks.error:find('unavailable'))
s.GetPlaylistTracks('a')
local oldPage = take('GET', '/a/items?')
s.GetPlaylistTracks('b')
reply('GET', '/b/items?', 200, {items = {{item = other, is_local = true}}})
oldPage(200, {items = {{item = track}}})
assert(s.playlistTracks.playlistId == 'b' and not s.playlistTracks.items[1].isPlayable)
s.GetPlaylistTracks('private')
reply('GET', '/private/items?', 403, 'Insufficient client scope')
assert(s.playlistTracks.error:find('Clear Authentication'))
idle()

-- An ambiguous failure must not resend a write or display success.
s.playbackState.trackId = 'a'
s.likeTrack()
local _, interrupted = take('PUT', '/me/library?')
interrupted.done('timeout')
assert(not s.playbackState.isLiked)
local failed
s.AddToQueue('a', function(err) failed = err end)
reply('POST', '/queue?', 404)
assert(failed)
idle()

-- One refresh for simultaneous requests. Discard a refresh after sign-out.
auth.tokenExpiry = 0
s.GetQueue()
s.GetRecentlyPlayed()
local refresh = take('POST', '/api/token')
idle()
refresh(200, {access_token = 'renewed'})
reply('GET', '/queue', 204)
assert(s.queue.error == '' and not s.queue.current and #s.queue.items == 0)
reply('GET', '/recently-played?', 200, {items = {}})
assert(s.recent.error == '' and #s.recent.items == 0)
s.refreshAccessToken()
local signedOut = take('POST', '/api/token')
s.clearAuthentication()
signedOut(200, {access_token = 'discard', refresh_token = 'discard'})
assert(auth.accessToken == '' and auth.refreshToken == '')
frame('Search')
idle()
print('Music Browser tests passed')
