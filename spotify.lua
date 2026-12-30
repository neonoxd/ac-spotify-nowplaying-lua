-- Spotify Backend
local authserver = require('auth')
local Spotify = {}

-- Load INI configuration file from script directory
local scriptDir = ac.getFolder(ac.FolderID.ScriptOrigin)
local settingsPath = scriptDir .. '/settings.ini'

-- Constants
local SPOTIFY_AUTH_URL = 'https://accounts.spotify.com/authorize'
local SPOTIFY_TOKEN_URL = 'https://accounts.spotify.com/api/token'
local SPOTIFY_API_URL = 'https://api.spotify.com/v1'
local AUTH_SERVER = 'http://127.0.0.1:9876'
local REDIRECT_URI = AUTH_SERVER..'/callback'
local SCOPE = 'user-read-recently-played user-read-currently-playing user-read-playback-state user-modify-playback-state user-library-read user-library-modify playlist-read-private playlist-read-collaborative'
local MAX_RETRIES = 5
local PLAYLIST_PAGE_SIZE = 50
local PLAYLIST_TRACK_PAGE_SIZE = 100
local LIKED_SONGS_PAGE_SIZE = 50
-- Spotify refuses an offset on the collection context, so starting from a given
-- saved track means sending an explicit run of track URIs instead
local LIKED_SONGS_PLAY_BATCH = 50

-- Liked Songs is the user's library, not a playlist, so it gets a virtual entry
Spotify.LIKED_SONGS_ID = '__liked_songs__'
Spotify.userId = ''

Spotify.retries = 0
Spotify.overrideAuthPort = 9876 -- Default port for auth server, can be overridden in INI
Spotify.authServerRunning = false

-- OAuth Configuration
local oauthConfig = ac.storage{
  clientId = '',
  clientSecret = '',
  refreshToken = '',
  accessToken = '',
  tokenExpiry = 0,
}

Spotify.appSettings = ac.storage({
  showControls = false,
  colorTheme = rgbm(1, 1, 1, 1),
  showOnHover = false,
  enableSharing = true,
  useAlbumColor = false,
}, 'spotify_appSettings')

Spotify.extraSettings = ac.storage({
  albumArtMode = 'square', -- or 'vinyl'
  showSongDetails = true,
  songDetailsFontSize = 16,
  progressBarBackground = true,
  progressBarBackgroundInvert = false,
  progressBarLabel = true,
  showAlbumArt = true,
  useGlobalColors = true,
  widgetColorTheme = rgbm(1, 1, 1, 1),
  widgetColorThemeBg = rgbm(0.1, 0.1, 0.1, 0.8),
}, 'spotify_extraSettings')

-- Song history stack for quick-loading previous track metadata
Spotify.songHistory = {}
Spotify.maxHistorySize = 20

-- Playback state
Spotify.playbackState = {
  trackName = 'Nothing playing',
  artistName = 'N/A',
  albumName = '',
  albumArtUrl = '',
  isPlaying = false,
  duration = 0,
  progress = 0,
  error = '',
  lastUpdate = 0,
  trackUrl = '',
  trackId = '',
  isLiked = false,
  volume = 0,
  queue = {},
  type = 'track', -- or 'episode'
  dominantColor = rgbm(1, 1, 1, 1),
}

-- Replace the lists on sign-in so outstanding requests cannot populate a new user's browser.
local function newList()
  return { items = {}, loading = false, loaded = false, error = '', fetched = 0, total = 0, hasMore = false }
end

local session = 0
local legacyRoutes = {}
local refreshPending

local function resetSession()
  session = session + 1
  legacyRoutes = {}
  refreshPending = nil
  Spotify.userId = ''
  Spotify.retries = 0
  Spotify.songHistory = {}
  Spotify.playlists = newList()
  Spotify.playlistTracks = newList()
  Spotify.search = newList()
  Spotify.recent = newList()
  Spotify.queue = newList()
  Spotify.playbackState.queue = Spotify.queue.items
end
resetSession()

local function readJson(response)
  if not response or not response.body or response.body == '' then return nil end
  local ok, data = pcall(JSON.parse, response.body)
  if ok and type(data) == 'table' then return data end
end

-- Load config from INI file to ac.storage
function Spotify.loadConfigFile()

  -- Load INI from script directory
  local iniConfig = ac.INIConfig.load(settingsPath, ac.INIFormat.Extended)
  
  if not iniConfig then
    ac.log('Spotify: ERROR - settings.ini not found at '..settingsPath)
    return
  end
  
  -- Try to read from settings.ini
  local clientId = iniConfig:get('SPOTIFY', 'CLIENT_ID', '')
  local clientSecret = iniConfig:get('SPOTIFY', 'CLIENT_SECRET', '')
  local overrideAuthPort = iniConfig:get('SPOTIFY', 'OVERRIDE_AUTH_PORT', '')

  if overrideAuthPort ~= '' then
    AUTH_SERVER = 'http://127.0.0.1:'..overrideAuthPort
    Spotify.overrideAuthPort = tonumber(overrideAuthPort)
  end
  REDIRECT_URI = AUTH_SERVER..'/callback'
  
  -- Trim whitespace
  if clientId then
    clientId = clientId:match('^%s*(.-)%s*$') or ''
  else
    clientId = ''
  end
  
  if clientSecret then
    clientSecret = clientSecret:match('^%s*(.-)%s*$') or ''
  else
    clientSecret = ''
  end
  
  oauthConfig.clientId = clientId
  oauthConfig.clientSecret = clientSecret
end

-- Save current config to INI file
function Spotify.saveConfigFile()
  local iniConfig = ac.INIConfig.load(settingsPath, ac.INIFormat.Default)
  
  if not iniConfig then
    ac.log('Spotify: Could not load settings.ini for saving')
    return
  end
  
  iniConfig:setAndSave('SPOTIFY', 'CLIENT_ID', oauthConfig.clientId)
  iniConfig:setAndSave('SPOTIFY', 'CLIENT_SECRET', oauthConfig.clientSecret)
  ac.log('Spotify: Config saved to settings.ini')
end

-- Helper: Encode string to base64 (for Authorization header)
local function base64Encode(str)
  local b = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  return ((str:gsub('.', function(x)
    local r, b = '', x:byte()
    for i = 8, 1, -1 do r = r..(b % 2 ^ i >= 2 ^ (i - 1) and '1' or '0') end
    return r
  end)..'0000'):gsub('%d%d%d?%d?%d?%d?', function(x)
    if (#x < 6) then return '' end
    local c = 0
    for i = 1, 6 do c = c + (x:sub(i, i) == '1' and 2 ^ (6 - i) or 0) end
    return b:sub(c + 1, c + 1)
  end)..({ '', '==', '=' })[#str % 3 + 1])
end

-- Add URL encoding helper function near the top with other helpers
local function urlEncode(str)
  return str:gsub('([^%w%-_.~])', function(c)
    return string.format('%%%02X', string.byte(c))
  end)
end

-- Parse Song Metadata
local function parseTrackMetadata(json)
  local song = {}

  song.trackName = json.item.name or 'Unknown Track'
  song.duration = json.item.duration_ms or 0
  if json.item.artists and #json.item.artists > 0 then
    local names = {}
    for _, artist in ipairs(json.item.artists) do
      table.insert(names, artist.name)
    end
    song.artistName = table.concat(names, ', ')
  elseif json.currently_playing_type == 'episode' then
    song.artistName = (json.item.show and json.item.show.publisher) or 'Unknown Publisher'
  else
    song.artistName = 'Unknown Artist'
  end
  song.trackUrl = (json.item.external_urls and json.item.external_urls.spotify) or ''
  song.trackId = json.item.id or ''

  if json.item.album then
    song.albumArtUrl = (json.item.album.images and #json.item.album.images > 0 and json.item.album.images[1].url) or ''
    song.albumName = json.item.album.name or ''
  elseif json.item.images and json.currently_playing_type == 'episode' then
    song.albumArtUrl = (json.item.images and #json.item.images > 0 and json.item.images[1].url) or ''
    song.albumName = json.item.show and json.item.show.name or ''
  else
    song.albumArtUrl = ''
    song.albumName = ''
  end

  song.currently_playing_type = json.currently_playing_type or 'track'

  return song
end

-- Save current song metadata to history stack
local function pushCurrentSongToHistory()
  local state = Spotify.playbackState
  -- Only push if there's an actual track playing
  if state.trackName and state.trackName ~= 'Nothing playing' and state.trackName ~= '' then
    local snapshot = {
      trackName = state.trackName,
      artistName = state.artistName,
      albumName = state.albumName,
      albumArtUrl = state.albumArtUrl,
      duration = state.duration,
      trackUrl = state.trackUrl,
      dominantColor = state.dominantColor,
    }
    table.insert(Spotify.songHistory, snapshot)
    -- Trim history if it exceeds max size
    if #Spotify.songHistory > Spotify.maxHistorySize then
      table.remove(Spotify.songHistory, 1)
    end
  end
end

-- Generate auth URL for user to visit
function Spotify.generateAuthUrl()
  if oauthConfig.clientId == '' then
    return nil
  end
  
  local params = {
    'client_id='..oauthConfig.clientId,
    'response_type=code',
    'redirect_uri='..urlEncode(REDIRECT_URI),  -- URL encode the redirect URI
    'scope='..SCOPE:gsub(' ', '%%20'),
    'show_dialog=true'
  }
  
  return SPOTIFY_AUTH_URL..'?'..table.concat(params, '&')
end

-- Start the auth server to listen for Spotify's callback with the authorization code
function Spotify.runAuthServer()
  ac.log('Spotify: Trying to start auth server process on port '..Spotify.overrideAuthPort)
  Spotify.authServerRunning = false

  authserver.StartAuthServer(Spotify.overrideAuthPort, function(authCode)
    if authCode and authCode ~= '' then
      ac.log('Spotify: Received auth code from server: ' .. (authCode:sub(1, 5) .. '...'))
      Spotify.exchangeAuthCode(authCode, function(exchange_err, message)
        if exchange_err then
          ui.toast(ui.Icons.Error, 'Authentication failed: '..message)
        else
          ui.toast(ui.Icons.Success, 'Authentication successful')
          Spotify.getPlaybackState()
        end
      end)
    else
      ac.log('Spotify: Auth server callback received no code')
    end
  end)
end

-- Exchange authorization code for refresh token
function Spotify.exchangeAuthCode(authCode, callback)

  if oauthConfig.clientId == '' or oauthConfig.clientSecret == '' then
    if callback then callback(true, 'Client ID or Secret not configured') end
    return
  end
  
  Spotify.playbackState.error = ''
  
  local account = session
  Spotify._ExchangeAuthCode(authCode, function(err, response)
    if account ~= session then return end
    local data = not err and readJson(response)
    if not data or not data.access_token or not data.refresh_token then
      Spotify.playbackState.error = 'Token exchange failed. Please authorize again.'
      if callback then callback(true, Spotify.playbackState.error) end
      return
    end

    resetSession()
    oauthConfig.accessToken = data.access_token
    oauthConfig.refreshToken = data.refresh_token
    oauthConfig.tokenExpiry = os.time() + (tonumber(data.expires_in) or 3600)
    Spotify.playbackState.error = ''
    Spotify.saveConfigFile()
    if callback then callback(false, 'Authentication successful') end
  end)
end

-- Polling and opening a tab can both encounter the same expired access token.
function Spotify.refreshAccessToken(callback)
  if oauthConfig.refreshToken == '' then
    if callback then callback(true, 'No refresh token available') end
    return
  end
  if refreshPending then
    if callback then table.insert(refreshPending, callback) end
    return
  end

  local pending = { callback }
  refreshPending = pending
  Spotify._RefreshToken(function(err, response)
    if refreshPending ~= pending then return end
    refreshPending = nil
    local data = not err and readJson(response)
    local failed = not (data and data.access_token)
    local message = 'Token refreshed'
    if failed then
      message = 'Token refresh failed. Please re-authorize in settings.'
      Spotify.playbackState.error = message
      ui.toast(ui.Icons.Warning, message)
    else
      oauthConfig.accessToken = data.access_token
      oauthConfig.refreshToken = data.refresh_token or oauthConfig.refreshToken
      oauthConfig.tokenExpiry = os.time() + (tonumber(data.expires_in) or 3600)
    end
    for _, done in ipairs(pending) do done(failed, message) end
  end)
end

-- Check if token is expired and refresh if needed
function Spotify.ensureValidToken(callback)
  if oauthConfig.accessToken == '' then
    if callback then callback(true, 'Not authenticated') end
    Spotify.clearPlaybackState()
    Spotify.playbackState.error = 'Authentication required'
    return false
  end
  
  if os.time() > oauthConfig.tokenExpiry - 60 then
    Spotify.refreshAccessToken(callback)
    return false
  end
  
  if callback then callback(false, '') end
  return true
end

-- Shared by the browser and library calls. Only try a legacy route on a
-- definite rejection, never replay a write after a timeout, 429 or server error.
local function request(method, path, done, options)
  local legacyPath = options and options.legacy
  local route = options and options.route
  local body = options and options.body
  local account = session
  local retried = false
  local function send(useLegacy, firstFailure)
    if account ~= session then return end
    local token = oauthConfig.accessToken
    local headers = { Authorization = 'Bearer '..token, ['Content-Type'] = 'application/json' }
    web.request(method, SPOTIFY_API_URL..(useLegacy and legacyPath or path), headers, body or '', function(err, response)
      if account ~= session then return end
      if err or not response then
        done(tostring(err or 'No response from Spotify'))
        return
      end

      local status = response.status
      if status == 401 and not retried then
        retried = true
        if token ~= oauthConfig.accessToken then
          send(useLegacy, firstFailure)
        else
          Spotify.refreshAccessToken(function(failed, msg)
            if failed then done(msg) else send(useLegacy, firstFailure) end
          end)
        end
        return
      end

      if status >= 200 and status < 300 then
        if route then legacyRoutes[route] = useLegacy end
        done(nil, response)
        return
      end
      local unsupported = status == 404 or status == 405 or status == 410 or status == 501
        or status == 400 or (status == 403 and not tostring(response.body):lower():find('scope', 1, true))
      if legacyPath and not firstFailure and unsupported then
        send(not useLegacy, response)
        return
      end
      -- A restricted playlist can return 404 on /items and 403 on /tracks.
      -- Show the error from the preferred route if neither is supported.
      if firstFailure and unsupported then
        response = firstFailure
        status = response.status
      end
      local message = 'Spotify request failed (HTTP '..status..')'
      if status == 429 then message = 'Spotify rate limit reached. Try again later.' end
      if status == 401 then message = 'Please re-authorize in settings.' end
      done(message, response)
    end)
  end

  Spotify.ensureValidToken(function(failed, msg)
    if failed then done(msg) else send(route and legacyRoutes[route] or false) end
  end)
end

-- Set Volume
function Spotify.setVolume(volume, callback)
  Spotify.ensureValidToken(function(has_error, ensure_token_err)
    if has_error then
      if callback then callback(has_error, ensure_token_err) end
      return
    end

    Spotify._SetVolume(volume, function(err, response)
      if err then 
        if callback then callback(true, tostring(err)) end
        return
      end

      Spotify.playbackState.volume = volume
      if callback then callback(false, volume) end
    end)
    
  end)
end

-- Send Player Command
function Spotify.playerCommand(action, callback)
  Spotify.ensureValidToken(function(has_error, ensure_token_err)
    if has_error then
      if callback then callback(has_error, ensure_token_err) end
      return
    end

    Spotify._PlayerCommand(action, function(err, response)
      if err then 
        if callback then callback(true, tostring(err)) end
        return
      end

      if callback then callback(false, action) end
    end)

  end) 
end

-- The first item of /queue is upcoming, not necessarily the song just started.
function Spotify.nextTrack()
  pushCurrentSongToHistory()
  Spotify.playerCommand('next', function(err)
    if not err then setTimeout(Spotify.getPlaybackState, 0.6) end
  end)
end

-- Previous Track
function Spotify.prevTrack()
  Spotify.playerCommand('previous', function()
    -- Quick-load previous song metadata from history if available
    local historySize = #Spotify.songHistory
    if historySize > 0 then
      local prev = Spotify.songHistory[historySize]
      table.remove(Spotify.songHistory, historySize)

      Spotify.playbackState.progress = 0
      Spotify.playbackState.trackName = prev.trackName
      Spotify.playbackState.duration = prev.duration
      Spotify.playbackState.artistName = prev.artistName
      Spotify.playbackState.trackUrl = prev.trackUrl
      Spotify.playbackState.albumName = prev.albumName
      Spotify.playbackState.albumArtUrl = prev.albumArtUrl
      Spotify.playbackState.dominantColor = prev.dominantColor
      Spotify.playbackState.isPlaying = true

      ac.log('Spotify: Quick-loaded previous track from history: '..prev.trackName)
    end
  end)
end

-- /me/tracks is still used for listing saved tracks. Only contains and
-- save/remove moved to /me/library, which expects URIs instead of IDs.
local function libraryRequest(method, trackId, done)
  local suffix = method == 'GET' and '/contains' or ''
  request(method, '/me/library'..suffix..'?uris='..urlEncode('spotify:track:'..trackId), done, {
    legacy = '/me/tracks'..suffix..'?ids='..urlEncode(trackId),
    route = 'library:'..method,
  })
end

function Spotify.checkIsLiked(trackId, callback)
  if not trackId or trackId == '' then
    if callback then callback(true, 'No track ID') end
    return
  end
  libraryRequest('GET', trackId, function(err, response)
    local data = not err and readJson(response)
    if not data or type(data[1]) ~= 'boolean' then
      if callback then callback(true, err or 'Invalid library response') end
      return
    end
    if Spotify.playbackState.trackId == trackId then Spotify.playbackState.isLiked = data[1] end
    if callback then callback(false, data[1]) end
  end)
end

-- Canvas for dominant color extraction (reused to avoid creating new ones)
local colorCanvas = nil
local colorCanvasSize = 64 -- Small size is sufficient for color sampling

-- Extract dominant color from album art URL
function Spotify.extractDominantColor(albumArtUrl, callback)
  if not albumArtUrl or albumArtUrl == '' then
    if callback then callback(true, 'No album art URL') end
    return
  end

  -- Create canvas if not exists
  if not colorCanvas then
    colorCanvas = ui.ExtraCanvas(vec2(colorCanvasSize, colorCanvasSize))
  end

  -- Draw the album art to the canvas (CSP will fetch from URL automatically)
  colorCanvas:clear(rgbm.colors.transparent)
  colorCanvas:update(function()
    ui.drawImage(albumArtUrl, vec2(0, 0), vec2(colorCanvasSize, colorCanvasSize))
  end)

  -- Access pixel data asynchronously
  colorCanvas:accessData(function(err, data)
    if err or not data then
      ac.log('Spotify: Failed to access album art data: '..(err or 'unknown error'))
      if callback then callback(true, err or 'Failed to access data') end
      return
    end

    -- Sample colors from a grid of points (avoiding edges which might have artifacts)
    local sampleColor = rgbm()
    local totalR, totalG, totalB = 0, 0, 0
    local totalWeight = 0
    local step = math.floor(colorCanvasSize / 8) -- 8x8 sample grid
    local margin = step -- Skip edge pixels

    for x = margin, colorCanvasSize - margin - 1, step do
      for y = margin, colorCanvasSize - margin - 1, step do
        data:colorTo(sampleColor, x, y)
        -- Only count pixels with some alpha (not transparent)
        if sampleColor.mult > 0.5 then
          local r, g, b = sampleColor.r, sampleColor.g, sampleColor.b
          local maxC = math.max(r, g, b)
          local minC = math.min(r, g, b)
          
          -- Calculate saturation (0-1)
          local sat = 0
          if maxC > 0 then
            sat = (maxC - minC) / maxC
          end
          
          -- Weight by saturation^2 - strongly favor vibrant colors
          -- Add small base weight so desaturated images still work
          local weight = 0.1 + sat * sat
          
          totalR = totalR + r * weight
          totalG = totalG + g * weight
          totalB = totalB + b * weight
          totalWeight = totalWeight + weight
        end
      end
    end

    data:dispose()

    if totalWeight > 0 then
      -- Calculate weighted average color
      local avgR = totalR / totalWeight
      local avgG = totalG / totalWeight
      local avgB = totalB / totalWeight

      -- Convert to HSV for saturation/brightness adjustment
      local maxC = math.max(avgR, avgG, avgB)
      local minC = math.min(avgR, avgG, avgB)
      local delta = maxC - minC

      -- Calculate hue
      local hue = 0
      if delta > 0 then
        if maxC == avgR then
          hue = 60 * (((avgG - avgB) / delta) % 6)
        elseif maxC == avgG then
          hue = 60 * (((avgB - avgR) / delta) + 2)
        else
          hue = 60 * (((avgR - avgG) / delta) + 4)
        end
      end

      -- Calculate saturation and value
      local sat = maxC > 0 and (delta / maxC) or 0
      local val = maxC

      -- Boost saturation for vibrancy (1.5x, capped at 1.0)
      sat = math.min(1.0, sat * 1.5)
      
      -- Ensure minimum brightness for text readability
      val = math.max(0.5, val)

      -- Convert back to RGB
      local c = val * sat
      local x = c * (1 - math.abs((hue / 60) % 2 - 1))
      local m = val - c

      local r1, g1, b1 = 0, 0, 0
      if hue < 60 then
        r1, g1, b1 = c, x, 0
      elseif hue < 120 then
        r1, g1, b1 = x, c, 0
      elseif hue < 180 then
        r1, g1, b1 = 0, c, x
      elseif hue < 240 then
        r1, g1, b1 = 0, x, c
      elseif hue < 300 then
        r1, g1, b1 = x, 0, c
      else
        r1, g1, b1 = c, 0, x
      end

      avgR = r1 + m
      avgG = g1 + m
      avgB = b1 + m

      Spotify.playbackState.dominantColor = rgbm(avgR, avgG, avgB, 1)
      --ac.log('Spotify: Dominant color extracted: R='..string.format('%.2f', avgR)..' G='..string.format('%.2f', avgG)..' B='..string.format('%.2f', avgB))
    else
      -- Fallback to default
      --Spotify.playbackState.dominantColor = rgbm(0.2, 0.2, 0.2, 1)
    end

    if callback then callback(false, Spotify.playbackState.dominantColor) end
  end)
end

-- Save (like) the current track
local function setLiked(liked, callback)
  local state = Spotify.playbackState
  local trackId = state.trackId
  if trackId == '' or state.type ~= 'track' then
    if callback then callback(true, 'No track ID') end
    return
  end
  libraryRequest(liked and 'PUT' or 'DELETE', trackId, function(err)
    if err then
      ui.toast(ui.Icons.Warning, err)
      if callback then callback(true, err) end
      return
    end
    if state.trackId == trackId then state.isLiked = liked end
    ui.toast(ui.Icons.Heart, liked and 'Added to Liked Songs' or 'Removed from Liked Songs')
    if callback then callback(false, liked) end
  end)
end

function Spotify.likeTrack(callback)
  setLiked(true, callback)
end

function Spotify.unlikeTrack(callback)
  setLiked(false, callback)
end

-- Play
function Spotify.play()
  Spotify.playerCommand('play')
  Spotify.playbackState.isPlaying = true
end

-- Pause
function Spotify.pause()
  Spotify.playerCommand('pause')
  Spotify.playbackState.isPlaying = false
end

-- Get Playback State and currently playing track info
function Spotify.getPlaybackState()
  local state = Spotify.playbackState
  if Spotify.retries >= MAX_RETRIES then return end

  request('GET', '/me/player?additional_types=track,episode', function(err, response)
    if err then
      state.error = err
      if response and (response.status == 401 or response.status == 403) then
        Spotify.retries = Spotify.retries + 1
      end
      return
    end
    Spotify.retries = 0
    state.error = ''
    local json = readJson(response)
    if not json or type(json.item) ~= 'table' then
      Spotify.clearPlaybackState()
      return
    end
    state.isPlaying = json.is_playing or false
    state.progress = json.progress_ms or 0
    local song = parseTrackMetadata(json)
    local trackChanged = song.trackId ~= state.trackId
    state.trackName = song.trackName
    state.duration = song.duration
    state.artistName = song.artistName
    state.trackUrl = song.trackUrl
    state.trackId = song.trackId
    state.albumName = song.albumName
    state.albumArtUrl = song.albumArtUrl
    state.type = song.currently_playing_type

    if trackChanged then
      state.isLiked = false
      if state.type == 'track' then Spotify.checkIsLiked(song.trackId) end
      if song.albumArtUrl ~= '' then
        ui.onImageReady(song.albumArtUrl, function()
          Spotify.extractDominantColor(song.albumArtUrl)
        end)
      end
    end
    if json.device and json.device.volume_percent then state.volume = json.device.volume_percent end
    state.lastUpdate = os.time()
  end)
end

-- Clear playback state (used when auth fails or no track playing)
function Spotify.clearPlaybackState()
  Spotify.playbackState.trackId = ''
  Spotify.playbackState.trackUrl = ''
  Spotify.playbackState.isLiked = false
  Spotify.playbackState.trackName = 'Nothing playing'
  Spotify.playbackState.artistName = 'N/A'
  Spotify.playbackState.albumName = ''
  Spotify.playbackState.albumArtUrl = ''
  Spotify.playbackState.isPlaying = false
  Spotify.playbackState.duration = 0
  Spotify.playbackState.progress = 0
  Spotify.playbackState.dominantColor = rgbm(0, 0, 0, 1)
end

-- Get config (for settings UI)
function Spotify.getOauthConfig()
  return oauthConfig
end

function Spotify.clearAuthentication()
  oauthConfig.refreshToken = ''
  oauthConfig.accessToken = ''
  oauthConfig.tokenExpiry = 0
  resetSession()
  Spotify.clearPlaybackState()
end

function Spotify.AddToQueue(trackId, callback)
  if not trackId or not trackId:match('^%w+$') then
    if callback then callback(true, 'Invalid track ID') end
    return
  end
  request('POST', '/me/player/queue?uri='..urlEncode('spotify:track:'..trackId), function(err, response)
    if response and response.status == 404 then err = 'Open Spotify and start playback before adding to the queue.' end
    if not err then Spotify.queue.dirty = true end
    if callback then callback(err ~= nil, err) end
  end)
end

-- Seek to position in current track
function Spotify.Seek(positionMs)
  positionMs = math.floor(positionMs)
  Spotify.ensureValidToken(function(has_error, ensure_token_err)

    if has_error then
      ac.error('Spotify: Cannot seek - '..ensure_token_err)
      return
    end

    Spotify._Seek(positionMs, function(err, response)
      if err then
        ac.error('Spotify: Seek error: '..tostring(err))
        return
      end
    end)
  end)
end

-- Music Browser

-- A new selection or query supersedes the last one, even for A -> B -> A.
local function loadList(list, path, parse, options)
  local pending = {}
  list.pending = pending
  list.loading = true
  list.error = ''
  request('GET', path, function(err, response)
    if list.pending ~= pending then return end
    list.loading = false
    list.loaded = false
    if err then
      if response and response.status == 403 and options and options.forbidden then err = options.forbidden end
      if response and response.status == 404 and list == Spotify.queue then
        err = 'Open Spotify and start playback on a device to see the queue.'
      end
      if response and response.status == 404 and list.playlistId then
        err = 'Playlist unavailable. Spotify editorial and some private playlists cannot be browsed.'
      end
      list.error = err
      return
    end
    local data = readJson(response)
    if response.status == 204 and list == Spotify.queue then data = { queue = {} } end
    if data and parse(data) then
      list.loaded = true
    else
      list.error = 'Could not read the Spotify response.'
    end
  end, options)
end

-- Pick the smallest available cover (thumbnails don't need the 640px one)
local function smallestImageUrl(images)
  if not images or #images == 0 then return '' end
  return images[#images].url or ''
end

-- Parse one entry of /me/playlists
local function parsePlaylist(item)
  if not item or type(item) ~= 'table' or not item.id then return nil end
  local ownerId = (item.owner and item.owner.id) or ''
  return {
    id = item.id,
    uri = item.uri or ('spotify:playlist:'..item.id),
    name = item.name or 'Untitled playlist',
    ownerId = ownerId,
    ownerName = (item.owner and item.owner.display_name) or '',
    -- Discover Weekly, Release Radar, daylist and friends are owned by 'spotify'
    isSpotifyOwned = ownerId == 'spotify',
    trackCount = (item.items and item.items.total) or (item.tracks and item.tracks.total) or 0,
    coverUrl = smallestImageUrl(item.images),
  }
end

-- Stand-in row for the user's saved tracks, which have no playlist of their own
local function likedSongsEntry()
  return {
    id = Spotify.LIKED_SONGS_ID,
    uri = '',
    name = 'Liked Songs',
    ownerId = '',
    ownerName = '',
    isSpotifyOwned = false,
    isLikedSongs = true,
    trackCount = 0,
    coverUrl = 'controls/like.png',
  }
end

-- Liked Songs first, then Spotify's own playlists, then the user's own.
-- Everything keeps its API order within its group.
local function sortPlaylists(list)
  local ordered, pinned, rest = {}, {}, {}
  for _, playlist in ipairs(list.items) do
    if playlist.isLikedSongs then
      table.insert(ordered, playlist)
    elseif playlist.isSpotifyOwned then
      table.insert(pinned, playlist)
    else
      table.insert(rest, playlist)
    end
  end
  for _, playlist in ipairs(pinned) do
    table.insert(ordered, playlist)
  end
  for _, playlist in ipairs(rest) do
    table.insert(ordered, playlist)
  end
  list.items = ordered
end

-- Track objects occur directly in the queue and search results, under
-- "item" in modern playlist responses and under "track" in older ones.
local function parseSong(track, position, isLocal)
  if type(track) ~= 'table' or not track.name then return nil end
  local song = parseTrackMetadata({ item = track, currently_playing_type = track.type })
  song.position = position
  song.uri = track.uri or (track.id and 'spotify:'..(track.type or 'track')..':'..track.id) or ''
  song.albumArtUrl = smallestImageUrl(track.album and track.album.images or track.images)
  song.isLocal = isLocal or track.is_local == true
  song.isPlayable = not song.isLocal and track.is_playable ~= false and song.uri ~= ''
  return song
end

local function finishPage(list, data, offset)
  -- Count skipped/unavailable entries too so the next offset stays correct.
  list.fetched = offset + #data.items
  list.total = data.total or list.fetched
  list.hasMore = #data.items > 0 and list.fetched < list.total
end

local playlistPermission = 'Playlist access denied. Clear Authentication in settings and authorize again to grant playlist access.'

function Spotify.GetPlaylists(append)
  local list = Spotify.playlists
  if list.loading then return end
  local offset = append and list.fetched or 0
  loadList(list, '/me/playlists?limit='..PLAYLIST_PAGE_SIZE..'&offset='..offset, function(data)
    if type(data.items) ~= 'table' then return false end
    if not append then list.items = { likedSongsEntry() } end
    for _, item in ipairs(data.items) do
      local playlist = parsePlaylist(item)
      if playlist then table.insert(list.items, playlist) end
    end
    sortPlaylists(list)
    finishPage(list, data, offset)
    return true
  end, { forbidden = playlistPermission })
end

function Spotify.GetPlaylistTracks(playlistId, append)
  if not playlistId or playlistId == '' then return end
  if not append or Spotify.playlistTracks.playlistId ~= playlistId then
    Spotify.playlistTracks = newList()
  end
  local list = Spotify.playlistTracks
  if list.loading then return end
  list.playlistId = playlistId
  local offset = list.fetched
  local liked = playlistId == Spotify.LIKED_SONGS_ID
  local path = '/me/tracks?limit='..LIKED_SONGS_PAGE_SIZE..'&offset='..offset
  local legacy
  if not liked then
    -- The signed-in user's market is implicit. Avoid a field projection here:
    -- older apps can receive "track" even when /items is supported.
    local base = '/playlists/'..urlEncode(playlistId)
    local page = '?limit='..PLAYLIST_TRACK_PAGE_SIZE..'&offset='..offset
    path = base..'/items'..page
    legacy = base..'/tracks'..page
  end

  loadList(list, path, function(data)
    if type(data.items) ~= 'table' then return false end
    for i, entry in ipairs(data.items) do
      if type(entry) == 'table' then
        local song = parseSong(entry.item or entry.track, offset + i - 1, entry.is_local)
        if song then table.insert(list.items, song) end
      end
    end
    finishPage(list, data, offset)
    for _, playlist in ipairs(Spotify.playlists.items) do
      if playlist.id == playlistId then playlist.trackCount = list.total end
    end
    return true
  end, {
    forbidden = liked and 'Please re-authorize in settings to grant library access.' or playlistPermission,
    legacy = legacy,
    route = legacy and 'playlistItems',
  })
end

function Spotify.GetQueue()
  local list = Spotify.queue
  if list.loading then return end
  list.dirty = false
  list.trackId = Spotify.playbackState.trackId
  list.updated = os.time()
  loadList(list, '/me/player/queue', function(data)
    if type(data.queue) ~= 'table' then return false end
    list.current = parseSong(data.currently_playing, 0)
    list.items = {}
    for i, item in ipairs(data.queue) do
      local song = parseSong(item, i - 1)
      if song then table.insert(list.items, song) end
    end
    Spotify.playbackState.queue = list.items
    return true
  end, { forbidden = 'Queue access denied. Check your Spotify account and playback permissions.' })
end

function Spotify.GetRecentlyPlayed()
  local list = Spotify.recent
  if list.loading then return end
  list.updated = os.time()
  loadList(list, '/me/player/recently-played?limit=50', function(data)
    if type(data.items) ~= 'table' then return false end
    list.items = {}
    for i, entry in ipairs(data.items) do
      if type(entry) == 'table' then
        local song = parseSong(entry.track or entry.item, i - 1)
        if song then
          song.playedAt = entry.played_at
          table.insert(list.items, song)
        end
      end
    end
    return true
  end, {
    forbidden = 'Recently Played needs a new permission. In Spotify Now Playing settings, click Clear Authentication and authorize again. Other tabs still work.'
  })
end

local searchTypes = { 'track', 'playlist', 'album', 'artist' }
local searchLimit = 10

local function searchResult(item, kind, position)
  if type(item) ~= 'table' or not item.id or not item.name then return nil end
  local result
  if kind == 'track' then
    result = parseSong(item, position)
  elseif kind == 'playlist' then
    result = parsePlaylist(item)
  elseif kind == 'album' or kind == 'artist' then
    result = {
      name = item.name,
      coverUrl = smallestImageUrl(item.images),
      uri = item.uri or 'spotify:'..kind..':'..item.id,
      ownerName = item.artists and item.artists[1] and item.artists[1].name or '',
    }
  end
  if result then result.kind = kind end
  return result
end

function Spotify.Search(query, offset)
  query = query:match('^%s*(.-)%s*$')
  offset = offset or 0
  local list = Spotify.search
  list.query = query
  list.offset = offset
  list.resetScroll = true
  list.step = searchLimit
  list.items = {}
  list.hasMore = false
  if query == '' then
    Spotify.search = newList()
    return
  end
  local path = '/search?q='..urlEncode(query)..'&type='..table.concat(searchTypes, ',')
    ..'&limit='..searchLimit..'&offset='..offset
  local best = offset == 0
  loadList(list, best and path..'&best_match=true' or path, function(data)
    local top = best and data.best_match and data.best_match.items and data.best_match.items[1]
    local first = top and searchResult(top, top.type, 0)
    if first then
      first.best = true
      table.insert(list.items, first)
    end
    local valid = first ~= nil
    for _, kind in ipairs(searchTypes) do
      local page = data[kind..'s']
      if page and type(page.items) == 'table' then
        valid = true
        -- Search results can contain nulls, especially for playlists.
        for i = 1, searchLimit do
          local row = searchResult(page.items[i], kind, offset + i - 1)
          if row and (not first or row.uri ~= first.uri) then table.insert(list.items, row) end
        end
        if offset + searchLimit < 1000 and (page.next or (page.total or 0) > offset + searchLimit) then
          list.hasMore = true
        end
      end
    end
    return valid
  end, best and { legacy = path, route = 'search' } or nil)
end

-- Get the current user's profile, cached: only needed for the collection URI
function Spotify.GetCurrentUser(callback)
  if Spotify.userId ~= '' then
    if callback then callback(false, Spotify.userId) end
    return
  end

  request('GET', '/me', function(err, response)
    local data = not err and readJson(response)
    if not data or not data.id then
      if callback then callback(true, err or 'Could not read your Spotify profile') end
      return
    end
    Spotify.userId = data.id
    if callback then callback(false, Spotify.userId) end
  end)
end

--[[
  Context playback
]]

-- Body for /me/player/play. Context URIs are Spotify-generated, no escaping needed.
-- `startAt` is either a track URI or a 0-based index. Prefer the URI: Spotify counts
-- `offset.position` within the *playable* context, which leaves out tracks that are
-- unavailable, so it drifts out of sync with the row numbers of the playlist itself.
local function buildPlayBody(contextUri, startAt)
  if type(startAt) == 'string' and startAt ~= '' then
    return '{"context_uri":"'..contextUri..'","offset":{"uri":"'..startAt..'"},"position_ms":0}'
  end
  if type(startAt) == 'number' and startAt > 0 then
    return '{"context_uri":"'..contextUri..'","offset":{"position":'..math.floor(startAt)..'},"position_ms":0}'
  end
  return '{"context_uri":"'..contextUri..'","position_ms":0}'
end

-- Explicit list of tracks to play, used where a context offset isn't allowed
local function buildUrisBody(uris)
  local quoted = {}
  for _, uri in ipairs(uris) do
    table.insert(quoted, '"'..uri..'"')
  end
  return '{"uris":['..table.concat(quoted, ',')..'],"position_ms":0}'
end

-- Send a /me/player/play body. If nothing is currently active, finds the best
-- available device and retries once there.
local function startPlayback(body, callback)
  local function finish(err, response)
    if not err then
      Spotify.playbackState.isPlaying = true
      Spotify.queue.dirty = true
      Spotify.retries = 0
    elseif response and response.status == 403 then
      err = 'Playback denied. Check Spotify Premium and device permissions.'
    elseif response and response.status == 404 then
      err = 'No active Spotify device found'
    end
    if callback then callback(err ~= nil, err or 'Playback started') end
  end

  request('PUT', '/me/player/play', function(err, response)
    if not response or response.status ~= 404 then return finish(err, response) end
    request('GET', '/me/player/devices', function(deviceErr, result)
      local data = not deviceErr and readJson(result)
      local target
      for _, device in ipairs(data and data.devices or {}) do
        if device.id and not device.is_restricted then
          target = target or device.id
          if device.is_active then target = device.id break end
        end
      end
      if not target then
        return finish(deviceErr or 'No Spotify device available. Open Spotify on your phone or PC first.')
      end
      request('PUT', '/me/player/play?device_id='..urlEncode(target), finish, { body = body })
    end)
  end, { body = body })
end

function Spotify.PlayTrack(uri, callback)
  if not uri or not uri:match('^spotify:track:%w+$') then
    if callback then callback(true, 'Invalid track URI') end
    return
  end
  startPlayback(buildUrisBody({ uri }), callback)
end

-- Start playing a context, optionally from a given track
function Spotify.PlayContext(contextUri, startAt, callback)
  if not contextUri or contextUri == '' then
    if callback then callback(true, 'No context URI') end
    return
  end
  startPlayback(buildPlayBody(contextUri, startAt), callback)
end

-- Start playing a playlist, optionally from a given track (URI or 0-based index)
function Spotify.PlayPlaylist(playlistId, startAt, callback)
  if not playlistId or playlistId == '' then return end

  if playlistId == Spotify.LIKED_SONGS_ID then
    Spotify.PlayLikedSongs(startAt, callback)
    return
  end

  Spotify.PlayContext('spotify:playlist:'..playlistId, startAt, callback)
end

-- Collect up to LIKED_SONGS_PLAY_BATCH track URIs from the loaded library,
-- beginning at `startAtUri`
local function likedUrisFrom(startAtUri)
  local uris = {}
  local started = false
  for _, track in ipairs(Spotify.playlistTracks.items) do
    if not started and track.uri == startAtUri then
      started = true
    end
    if started and track.isPlayable and track.uri ~= '' then
      table.insert(uris, track.uri)
      if #uris >= LIKED_SONGS_PLAY_BATCH then break end
    end
  end
  return uris
end

-- Play the user's saved tracks. Spotify accepts the collection as a context but
-- rejects an offset on it ("Can't have offset for context type: COLLECTION"), so
-- starting from a specific song sends that run of tracks explicitly instead.
function Spotify.PlayLikedSongs(startAtUri, callback)
  if type(startAtUri) == 'string' and startAtUri ~= '' then
    local uris = likedUrisFrom(startAtUri)
    if #uris == 0 then
      if callback then callback(true, 'That track is not loaded yet') end
      return
    end
    startPlayback(buildUrisBody(uris), callback)
    return
  end

  Spotify.GetCurrentUser(function(err, userId)
    if err then
      if callback then callback(true, tostring(userId)) end
      return
    end
    startPlayback('{"context_uri":"spotify:user:'..userId..':collection","position_ms":0}', callback)
  end)
end

-- How many tracks a "play from here" on Liked Songs will actually queue up
function Spotify.LikedSongsPlayBatch()
  return LIKED_SONGS_PLAY_BATCH
end

-- Toggle shuffle mode
function Spotify.SetShuffle(enabled, callback)
  request('PUT', '/me/player/shuffle?state='..tostring(enabled), function(err)
    if callback then callback(err ~= nil, err or enabled) end
  end)
end

ac.onSharedEvent("AuthServer.Status", function(data)
    if data and data.status == "listening" then
        Spotify.authServerRunning = true
    else
        Spotify.authServerRunning = false
    end
end)

--[[ 
  API Request Functions - these are the low-level functions that make the actual HTTP requests to Spotify's API. 
  They are called by the higher-level functions above, which handle token management and response parsing.
]]

-- /api/token - refresh access token using refresh token
function Spotify._RefreshToken(callback)
  local auth = base64Encode(oauthConfig.clientId..':'..oauthConfig.clientSecret)

  local refresh_headers = {}
  refresh_headers['Authorization'] = 'Basic '..auth
  refresh_headers['Content-Type'] = 'application/x-www-form-urlencoded'
  local refresh_body = 'grant_type=refresh_token&refresh_token='..oauthConfig.refreshToken

  web.post(
    SPOTIFY_TOKEN_URL,
    refresh_headers,
    refresh_body,
    function(err, response)
      if callback then callback(err, response) end
    end
  )
end

-- /api/token - exchange auth code for access token
function Spotify._ExchangeAuthCode(authCode, callback)

  local auth = base64Encode(oauthConfig.clientId..':'..oauthConfig.clientSecret)
  
  local exchange_headers = {}
  exchange_headers['Authorization'] = 'Basic '..auth
  exchange_headers['Content-Type'] = 'application/x-www-form-urlencoded'
  local exchange_body = 'grant_type=authorization_code&code='..authCode..'&redirect_uri='..urlEncode(REDIRECT_URI)

  web.post(
    SPOTIFY_TOKEN_URL,
    exchange_headers,
    exchange_body,
    function(err, response)
      if callback then callback(err, response) end
    end)

end

-- /me/player/currently-playing - get current track info and playback state
function Spotify._GetCurrentlyPlaying(callback)
  local headers = {}
  headers['Authorization'] = 'Bearer '..oauthConfig.accessToken
  headers['Content-Type'] = 'application/json; charset=utf-8'

  web.request('GET',
    SPOTIFY_API_URL..'/me/player/currently-playing?additional_types=track,episode',
    headers, '', function(err, response)
      if callback then callback(err, response) end
    end
  )
end

-- /me/player/volume?volume_percent={volume} - set volume (0-100)
function Spotify._SetVolume(volume, callback)
  local auth_headers = {}
  auth_headers['Authorization'] = 'Bearer '..oauthConfig.accessToken
  auth_headers['Content-Type'] = 'application/json'
  web.request('PUT',
      SPOTIFY_API_URL..'/me/player/volume?volume_percent='..math.floor(volume),
      auth_headers, '', function(err, response)
        if callback then callback(err, response) end
      end
    )
end

-- /me/player/play, /pause, /next, /previous - various player actions
function Spotify._PlayerCommand(action, callback)
  local auth_headers = {}
  auth_headers['Authorization'] = 'Bearer '..oauthConfig.accessToken
  local endpoint = SPOTIFY_API_URL..'/me/player/'..action
  local method = (action == 'pause' or action == 'play') and 'PUT' or 'POST'
  web.request(method,
    endpoint,
    auth_headers, '', function(err, response)
      if callback then callback(err, response) end
    end
  )
end

-- /me/player/seek?position_ms={position} - seek to position in current track
function Spotify._Seek(positionMs, callback)
  local auth_headers = {}
  auth_headers['Authorization'] = 'Bearer '..oauthConfig.accessToken
  auth_headers['Content-Type'] = 'application/json'

  web.request('PUT',
    SPOTIFY_API_URL..'/me/player/seek?position_ms='..positionMs,
    auth_headers, '', function(err, response)
      if callback then callback(err, response) end
    end
  )
end

-- Load config from INI file on startup
Spotify.loadConfigFile()

return Spotify
