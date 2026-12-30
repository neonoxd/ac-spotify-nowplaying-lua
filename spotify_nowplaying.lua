local spotify = require('spotify')
local custom_ui = require('ui_util')

local REFRESH_INTERVAL = 5 -- seconds between API calls
local VOLUME_UPDATE_INTERVAL = 1 -- seconds between checking if we should update volume
local DWRITE_FONT = "Arial Unicode MS"
local COLOR_LERP_SPEED = 3 -- how fast color transitions (higher = faster)

-- Helper function to lerp between two RGBM colors
local function lerpColor(current, target, t)
  if not current or not target then return target or current end
  return rgbm(
    current.r + (target.r - current.r) * t,
    current.g + (target.g - current.g) * t,
    current.b + (target.b - current.b) * t,
    current.mult + (target.mult - current.mult) * t
  )
end

local spotifyRefreshTimer = REFRESH_INTERVAL + 1

local spotifyVolumeTimer = 0
local volumeChanged = false
local volumeTarget = -1

local spotifyAuthCodeInput = ''
local authUrl = nil
local authUrlGenerated = false

-- Color theme
local colorTheme = spotify.appSettings.colorTheme
local colorThemeTarget = spotify.appSettings.colorTheme

-- Sharing
local receivedTracks = {}
local SHARE_COOLDOWN = 2
local timeSinceShare = 0

-- Album name swapping
local albumSwapTimer = 0

local chatMessageEvent = nil
local sim = ac.getSim()
if sim.directMessagingAvailable then

  chatMessageEvent = ac.OnlineEvent({
    spotifySongId = ac.StructItem.string(),
    spotifySongTitle = ac.StructItem.string(128),
    spotifySongArtist = ac.StructItem.string(128),
    spotifyAlbumArtUrl = ac.StructItem.string(128),
  }, function (sender, data)
    ac.debug('Got message: from', sender and sender.index or -1)
    if sender.index == 0 or not spotify.appSettings.enableSharing then
      return
    end
    
    table.insert(receivedTracks, {
      id = data.spotifySongId,
      title = data.spotifySongTitle,
      artist = data.spotifySongArtist,
      albumArtUrl = data.spotifyAlbumArtUrl,
      senderName = sender and sender:driverName() or 'Unknown',
    })
  end)

end

local lastStateUpdateFrame = -1
local function updateState(dt)

  local currentFrame = sim.frame
  if currentFrame == lastStateUpdateFrame then
    return -- Already updated this frame
  end
  lastStateUpdateFrame = currentFrame

  local state = spotify.playbackState
  -- DEBUG
  ac.debug('..trackName: ', state.trackName)
  ac.debug('..artistName: ', state.artistName)
  ac.debug('..albumName: ', state.albumName)
  ac.debug('..isPlaying: ', state.isPlaying)
  ac.debug('..duration: ', state.duration)
  ac.debug('..progress: ', state.progress)
  ac.debug('..error: ', state.error)
  ac.debug('..volume: ', state.volume)
  ac.debug('..dominantColor: ', state.dominantColor)
  ac.debug('..currently_playing_type: ', state.type)

  -- Fetch current track every REFRESH_INTERVAL seconds
  spotifyRefreshTimer = spotifyRefreshTimer + dt
  if spotifyRefreshTimer > REFRESH_INTERVAL then
    spotify.getPlaybackState()
    spotifyRefreshTimer = 0
  end

  albumSwapTimer = albumSwapTimer + dt
  if albumSwapTimer > 10 then
    albumSwapTimer = 0
  end

  -- Update progress locally for smoother UI
  if state.isPlaying then
    state.progress = state.progress + (dt * 1000)
    state.progress = math.min(state.progress, state.duration)
  end

  -- Reset share timer after 10 seconds to prevent overflow
  timeSinceShare = timeSinceShare + dt
  if timeSinceShare > 10 then
    timeSinceShare = SHARE_COOLDOWN
  end
end

local function updateVolume(dt)
  spotifyVolumeTimer = spotifyVolumeTimer + dt
  -- Update volume every VOLUME_UPDATE_INTERVAL seconds
  if spotifyVolumeTimer > VOLUME_UPDATE_INTERVAL then
    if volumeChanged then
      spotify.setVolume(volumeTarget)
      volumeChanged = false
    end
    spotifyVolumeTimer = 0
  end
end

function script.windowMain(dt)
  
  local state = spotify.playbackState
  local config = spotify.getOauthConfig()
  
  -- Update target color and lerp towards it
  colorThemeTarget = spotify.appSettings.useAlbumColor and state.dominantColor or spotify.appSettings.colorTheme
  colorTheme = lerpColor(colorTheme, colorThemeTarget, math.min(1, dt * COLOR_LERP_SPEED))

  -- If not authenticated, show message and return early
  if config.refreshToken == '' or config.accessToken == '' then
    ui.beginOutline()
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 1, 0, 1))
    ui.pushFont(ui.Font.Title)
    ui.textWrapped('Please authenticate with Spotify in the settings tab (Top Right of the window) to display now playing information.')
    ui.popStyleColor()
    ui.popFont()
    ui.endOutline(rgbm(0, 0, 0, ac.windowFading()), 1)
    return
  end

  updateState(dt)
  updateVolume(dt)
  
  -- Display error if any
  if state.error ~= '' then
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 0.2, 0.2, 1))
    ui.textWrapped(state.error)
    ui.popStyleColor()
    return
  end

  if ac.windowFading() > 0.5 and spotify.appSettings.showOnHover then
    return
  end

  ui.pushStyleColor(ui.StyleColor.Text, colorTheme)
  if state.trackName and state.trackName ~= 'Nothing playing' then
    ui.beginGroup()

      -- Display album art if available
      local availableHeight = ui.availableSpaceY()
      local imageSize = math.min(200, math.max(120, availableHeight - 20))

      -- Height approximation, TODO: measure
      local noControlsHeight = 40
      local withControlsHeight = 70
      custom_ui.drawVinylAlbumArt(state, dt, imageSize)
      
      if ac.windowFading() > 0.5 then
        if spotify.appSettings.showControls then
          ui.offsetCursorY(imageSize / 2 - withControlsHeight)
        else
          ui.offsetCursorY(imageSize / 2 - noControlsHeight)
        end
      else
        ui.offsetCursorY(imageSize / 2 - withControlsHeight)
      end

      -- Badge if not focused
      if #receivedTracks > 0 and ac.windowFading() > 0.5 then
          local cursorPos = ui.getCursor()
          local badgeCenter = vec2(cursorPos.x, cursorPos.y)
          custom_ui.drawNumberedBadge(badgeCenter, #receivedTracks, rgbm(1, 0, 0, 1), rgbm(1, 1, 1, 1))
      end

      -- Metadata on right
      ui.beginGroup()

        -- Title 
        ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
          local scrollHeight = custom_ui.drawScrollingText('track_title_main', state.trackName, 18, ui.availableSpaceX(), colorTheme, dt)
        ui.popDWriteFont()
        ui.offsetCursorY(scrollHeight)

        -- Artist
        if state.artistName ~= '' then
          ui.pushDWriteFont(DWRITE_FONT)
            local colorThemeDimmed = colorTheme * rgbm(0.7, 0.7, 0.7, 0.8)
            if albumSwapTimer < 5 and state.type == 'episode' then
              scrollHeight = custom_ui.drawScrollingText('track_album_main', state.albumName, 16, ui.availableSpaceX(), colorThemeDimmed, dt)
            else
              scrollHeight = custom_ui.drawScrollingText('track_artist_main', state.artistName, 16, ui.availableSpaceX(), colorThemeDimmed, dt)
            end
          ui.popDWriteFont()
          ui.offsetCursorY(scrollHeight)
        end

        -- Display play progress
        if state.duration > 0 then
          local progressPercent = (state.progress / state.duration) * 100
          local durationMin = math.floor(state.duration / 1000 / 60)
          local durationSec = math.floor((state.duration / 1000) % 60)
          local progressMin = math.floor(state.progress / 1000 / 60)
          local progressSec = math.floor((state.progress / 1000) % 60)
          ui.text(string.format('Progress: %d:%02d / %d:%02d', 
            progressMin, progressSec, durationMin, durationSec))
          custom_ui.drawProgressBar(progressPercent / 100, vec2(ui.availableSpaceX(), 5), colorTheme, 
          function (percent)
            local newProgress = percent * state.duration
            spotify.Seek(newProgress)
            state.progress = newProgress
          end)
        end

        -- Controls
        if spotify.appSettings.showControls or ac.windowFading() < 0.5 then
          ui.pushFont(ui.Font.Main)
          if ui.iconButton('controls/prev.png', vec2(24, 24)) then
            spotify.prevTrack()
          end
          ui.sameLine()
          if state.isPlaying then
            if ui.iconButton('controls/pause.png', vec2(32, 24)) then
              spotify.pause()
            end
          else
            if ui.iconButton('controls/play.png', vec2(32, 24)) then
              spotify.play()
            end
          end
          -- Right click on play/pause opens the Music Browser
          if ui.itemHovered() then
            if ui.mouseClicked(ui.MouseButton.Right) then
              ac.setWindowOpen('spotify_playlists', true)
            end
            ui.setTooltip((state.isPlaying and 'Pause' or 'Play')..'\nRight click to open the Music Browser')
          end
          ui.sameLine()
          if ui.iconButton('controls/next.png', vec2(24, 24)) then
            spotify.nextTrack()
          end
          ui.sameLine()
          local likeLabel = state.isLiked and '♥' or '♡'
          if ui.button(likeLabel..'##Like', vec2(32, 24)) then
            if state.isLiked then
              spotify.unlikeTrack()
            else
              spotify.likeTrack()
            end
          end
        if ui.itemHovered() then
            ui.setTooltip(state.isLiked and 'Unlike this track' or 'Like this track')
          end
          ui.popFont()

          if spotify.appSettings.enableSharing and sim.directMessagingAvailable then
            -- Align Right
            -- Share button
            ui.sameLine()
            ui.setCursorX(ui.getCursorX() + ui.availableSpaceX() - (24 + 24))
            if ui.iconButton('controls/share.png', vec2(24, 24)) then
              if timeSinceShare > SHARE_COOLDOWN and chatMessageEvent then
                chatMessageEvent{
                  spotifySongId = spotify.playbackState.trackId or '',
                  spotifySongTitle = spotify.playbackState.trackName or '',
                  spotifySongArtist = spotify.playbackState.artistName or '',
                  spotifyAlbumArtUrl = spotify.playbackState.albumArtUrl or '',
                }
                ui.toast(ui.Icons.Info, 'Song shared!')
                timeSinceShare = 0
              else
                ui.toast(ui.Icons.Warning, 'Please wait before sharing again')
              end
            end

            if ui.itemHovered() then
              ui.setTooltip('Share this song with other drivers in your session!')
            end
  
            -- Inbox button with badge
            ui.sameLine()
            local inboxPos = ui.getCursor()
            if ui.iconButton('controls/inbox.png', vec2(24, 24)) then
              ui.openPopup('receivedSharesPopup')
            end

            if ui.itemHovered() then
              ui.setTooltip('Select a song shared by other drivers to add it to your queue!')
            end

            -- Draw badge if there are received tracks
            if #receivedTracks > 0 then
              local badgeCenter = vec2(inboxPos.x + 20, inboxPos.y + 2)
              custom_ui.drawNumberedBadge(badgeCenter, #receivedTracks, rgbm(1, 0, 0, 1), rgbm(1, 1, 1, 1))
            end
          end

          -- Volume control
          local value, changed = ui.slider('##VolumeSlider', state.volume, 0, 100, 'Volume: %.0f%%')
          if changed then
            state.volume = value
            volumeTarget = value
            volumeChanged = true
          end

        end

      ui.endGroup()

      -- Render received tracks popup
      if ui.beginPopup('receivedSharesPopup') then
        ui.text('Received Tracks from Drivers:')
        if #receivedTracks == 0 then
          ui.separator()
          ui.text('No tracks received yet.')
        else
          for i, track in ipairs(receivedTracks) do
            ui.separator()
            local rowHeight = 50
            local cursor = ui.getCursor()

            -- Draw album art
            ui.image(track.albumArtUrl, vec2(rowHeight, rowHeight))

            -- Draw text next to artwork
            ui.setCursor(vec2(cursor.x + rowHeight + 8, cursor.y + 4))
            ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
              ui.dwriteDrawText(track.title, 14, ui.getCursor(), colorTheme)
            ui.popDWriteFont()

            ui.setCursor(vec2(cursor.x + rowHeight + 8, cursor.y + 22))
            ui.pushDWriteFont(DWRITE_FONT)
              -- artist name
              ui.dwriteDrawText(track.artist, 12, ui.getCursor(), colorTheme * rgbm(0.7, 0.7, 0.7, 0.8))
              -- sender name
              ui.offsetCursorY(16)
              ui.dwriteDrawText('Shared by: '..track.senderName, 10, ui.getCursor(), colorTheme * rgbm(0.7, 0.7, 0.7, 0.6))
            ui.popDWriteFont()

            -- Overlay a selectable on the entire row for click handling
            ui.setCursor(cursor)
            if ui.selectable('##track_'..i, false, 0, vec2(ui.availableSpaceX(), rowHeight)) then
              if not track.pending then
                track.pending = true
                spotify.AddToQueue(track.id, function(err, message)
                  track.pending = false
                  if err then
                    ui.toast(ui.Icons.Warning, message)
                    return
                  end
                  ui.toast(ui.Icons.Info, 'Queued '..track.title)
                  for index, entry in ipairs(receivedTracks) do
                    if entry == track then table.remove(receivedTracks, index) break end
                  end
                end)
              end
            end
            if ui.itemHovered() then
              ui.setTooltip('Click to add to queue')
            end
          end
          ui.separator()
          if ui.menuItem('Clear List') then
            receivedTracks = {}
          end
        end
        ui.endPopup()
      end

    ui.endGroup()

  else
    -- No track playing, show placeholder
    ui.beginGroup()
      local availableHeight = ui.availableSpaceY()
      local imageSize = math.min(64, availableHeight - 20)
      ui.image("icon.png", vec2(imageSize, imageSize))
      ui.sameLine()
      ui.beginGroup()
        ui.pushFont(ui.Font.Title)
        ui.offsetCursorY(15)
        ui.offsetCursorX(10)
        ui.textWrapped(state.trackName)
        ui.popFont()
        ui.offsetCursorY(5)
      ui.endGroup()
    ui.endGroup()
  end
  ui.popStyleColor()
end

function script.windowSettings(dt)
  local config = spotify.getOauthConfig()
  ui.text('Spotify API')
  ui.separator()
  if config.refreshToken == '' then
    ui.text('Setup Instructions')
    ui.textWrapped('1. Edit settings.ini and enter your Client ID and Client Secret from https://developer.spotify.com/dashboard')
    ui.textWrapped('2. Click "Generate Auth URL" visit the URL in your browser')
    ui.textWrapped('3. Login and authorize the app')
    ui.textWrapped('4.a If you are using the built-in auth server, you should be authenticated automatically now.')
    ui.textWrapped('4.b Otherwise paste the code from the url and click "Exchange Code for Token"')
    ui.separator()
    
    if config.clientId ~= '' and config.clientSecret ~= '' then
      if config.refreshToken == '' and ui.button('1. Generate Auth URL', vec2(ui.availableSpaceX(), 0)) then
        authUrlGenerated = false

        if not spotify.authServerRunning then
          spotify.runAuthServer()
        end

        authUrl = nil
        authUrl = spotify.generateAuthUrl()
        authUrlGenerated = true
        if authUrl then
          ac.log('---Spotify Auth URL---')
          ac.log(authUrl)
          ac.log('---Spotify Auth URL---')
          ac.console('Copy this URL and visit it in your browser to authorize:')
          ac.console(authUrl)
          ui.toast(ui.Icons.Info, 'Auth URL printed to console')
        end
      end

      if authUrl then
        if ui.button('Open Auth URL in Browser', vec2(ui.availableSpaceX(), 0)) then
          os.openURL(authUrl, false)
          authUrl = nil
        end
        ui.textWrapped('Click the button above and authorize the app')      
      end

      if spotify.authServerRunning then
        authUrlGenerated = false
      end

      if not spotify.authServerRunning and authUrlGenerated then
        ui.setNextItemWidth(ui.availableSpaceX() * 0.7)
        spotifyAuthCodeInput = ui.inputText('##authCode', spotifyAuthCodeInput)
        ui.sameLine()
        ui.text('Auth Code')
        if ui.button('2. Exchange Code for Token', vec2(ui.availableSpaceX(), 0)) then
          if spotifyAuthCodeInput ~= '' then
            spotify.exchangeAuthCode(spotifyAuthCodeInput, function(err, msg)
              if err then
                ui.toast(ui.Icons.Warning, 'Auth failed: '..msg)
              else
                ui.toast(ui.Icons.Check, msg)
                spotifyAuthCodeInput = ''
                authUrlGenerated = false
              end
            end)
          else
            ui.toast(ui.Icons.Warning, 'Please enter an authorization code')
          end
        end
      end
      
    else
      ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 1, 0, 1))
      ui.textWrapped('Please configure your Client ID and Client Secret in settings.ini first')
      ui.popStyleColor()
    end
    
    ui.separator()
  end
  
  if config.refreshToken ~= '' then
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(0, 1, 0, 1))
    ui.text('Status: Authenticated ✅')
    ui.text('Refreshing Token in '..math.floor((config.tokenExpiry - os.time()) / 60)..' minutes')
    ui.popStyleColor()
    
    if ui.button('Clear Authentication', vec2(ui.availableSpaceX(), 0)) then
      spotify.clearAuthentication()
      receivedTracks = {}
      ui.toast(ui.Icons.Info, 'Authentication cleared')
    end
    
    if ui.button('Refresh Access Token', vec2(ui.availableSpaceX(), 0)) then
      ui.toast(ui.Icons.Info, 'Refreshing access token...')
      spotify.retries = 0
      spotify.refreshAccessToken()
    end

    ui.pushStyleColor(ui.StyleColor.Text, rgbm(0.7, 0.7, 0.7, 1))
    ui.textWrapped('If Playlists or Recently Played reports missing access in the Music Browser, clear authentication and authorize again to grant the new permissions.')
    ui.popStyleColor()
  else
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 1, 0, 1))
    ui.text('Status: Not Authenticated')
    ui.popStyleColor()
    
    ui.separator()
    if spotify.authServerRunning then
      ui.pushStyleColor(ui.StyleColor.Text, rgbm(0, 1, 0, 1))
      ui.textWrapped('Auth server is running. Please complete the authentication steps above.')
      ui.popStyleColor()
    else
      ui.textWrapped('Auth server is not running. Click "Generate Auth URL" to start it and follow the steps above.')
    end
  end

  ui.text('Settings')
  ui.separator()

  if ui.checkbox('Enable Song Sharing', spotify.appSettings.enableSharing) then
    spotify.appSettings.enableSharing = not spotify.appSettings.enableSharing
  end

  if ui.checkbox('Always Show Track Controls', spotify.appSettings.showControls) then
    spotify.appSettings.showControls = not spotify.appSettings.showControls
  end

  if ui.checkbox('Only Show on Hover', spotify.appSettings.showOnHover) then
    spotify.appSettings.showOnHover = not spotify.appSettings.showOnHover
  end

  ui.text("App Color Theme")
  ui.separator()

  if ui.checkbox('Use Album Art as Color theme', spotify.appSettings.useAlbumColor) then
    spotify.appSettings.useAlbumColor = not spotify.appSettings.useAlbumColor
  end

  if not spotify.appSettings.useAlbumColor then
    if ui.colorButton("Color", colorTheme) then
      ui.openPopup("picker")
    end
    ui.sameLine()
    ui.text("Pick a color theme for the app")
  end

  if ui.beginPopup("picker") then
      local changed = ui.colorPicker("picker_color", spotify.appSettings.colorTheme)
      if changed then
          spotify.appSettings.colorTheme = spotify.appSettings.colorTheme
      end
      ui.endPopup()
  end

end

function script.windowAlbum(dt)
  updateState(dt)
  local state = spotify.playbackState
  local imageSize = math.min(ui.availableSpaceY(), ui.availableSpaceX())
  if spotify.extraSettings.albumArtMode == 'vinyl' then
    custom_ui.drawVinylAlbumArt(state, dt, imageSize)
  else
    if state.albumArtUrl and state.albumArtUrl ~= '' then
      ui.image(state.albumArtUrl, vec2(imageSize, imageSize))
    else
      ui.image("icon.png", vec2(imageSize, imageSize))
    end
  end
end

local progress_pos = vec2(0, 0)
local progress_size = vec2(0, 0)
function script.windowProgress(dt)
  progress_pos = ui.windowPos() + vec2(0, ui.windowSize().y)
  progress_size = ui.windowSize()
  updateState(dt)
  ac.debug('___.widgetColorTheme: ', spotify.extraSettings.widgetColorTheme)
  ac.debug('___.widgetColorThemeBg: ', spotify.extraSettings.widgetColorThemeBg)
  local state = spotify.playbackState
  local margin = 10
  local _colorTheme = spotify.extraSettings.useGlobalColors and colorTheme or spotify.extraSettings.widgetColorTheme
  
  -- Draw a rounded square for background if enabled
  if spotify.extraSettings.progressBarBackground then
    local cursorPos = ui.getCursor()
    local size = vec2(ui.availableSpaceX(), ui.availableSpaceY())

    local luminance = _colorTheme.r * 0.299 + _colorTheme.g * 0.587 + _colorTheme.b * 0.114
    local invertedColor = luminance > 0.7
      and rgbm(0, 0, 0, 0.6)      -- dark background
      or rgbm(1, 1, 1, 0.15)      -- light background
    local bgColor = spotify.extraSettings.progressBarBackgroundInvert and invertedColor or spotify.extraSettings.widgetColorThemeBg

    ui.drawRectFilled(cursorPos, vec2(cursorPos.x + size.x, cursorPos.y + size.y), bgColor, 8)
  end

  ui.beginGroup()

  ui.beginGroup()
    if spotify.extraSettings.showAlbumArt then
      -- Album Art
      ui.offsetCursor(margin)
      local artSize = ui.availableSpaceY() - margin
      if state.albumArtUrl and state.albumArtUrl ~= '' then
        local cursor = ui.getCursor()
        ui.drawImageRounded(state.albumArtUrl, cursor, cursor + vec2(artSize, artSize), 4)
        ui.offsetCursorX(artSize)
        
      else
        ui.image("icon.png", vec2(artSize, artSize))
      end
    end
  ui.endGroup()
  ui.sameLine()
  ui.beginGroup()
    -- metadata and progress bar
    if spotify.extraSettings.showSongDetails then
      local fontSize = spotify.extraSettings.songDetailsFontSize
      ui.offsetCursorY(margin - 4)
      -- Title 
      ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
      local scrollHeight = custom_ui.drawScrollingText('track_title', state.trackName, fontSize, ui.availableSpaceX() - margin, _colorTheme, dt)
      ui.popDWriteFont()
      ui.offsetCursorY(scrollHeight - 4)

      -- Artist
      if state.artistName ~= '' then
        ui.pushDWriteFont(DWRITE_FONT)
          local colorThemeDimmed = _colorTheme * rgbm(0.7, 0.7, 0.7, 0.8)
          if albumSwapTimer < 5 and state.type == 'episode' then
            scrollHeight = custom_ui.drawScrollingText('track_album', state.albumName, fontSize - 2, ui.availableSpaceX() - margin, colorThemeDimmed, dt)
          else
            scrollHeight = custom_ui.drawScrollingText('track_artist', state.artistName, fontSize - 2, ui.availableSpaceX() - margin, colorThemeDimmed, dt)
          end
        ui.popDWriteFont()
        ui.offsetCursorY(ui.measureDWriteText(state.artistName, fontSize - 2).y)
      end
    end
    local progressPercent = state.duration > 0 and (state.progress / state.duration) * 100 or 0
    local durationMin = math.floor(state.duration / 1000 / 60)
    local durationSec = math.floor((state.duration / 1000) % 60)
    local progressMin = math.floor(state.progress / 1000 / 60)
    local progressSec = math.floor((state.progress / 1000) % 60)

    if spotify.extraSettings.progressBarLabel then
      ui.pushStyleColor(ui.StyleColor.Text, _colorTheme)
        ui.text(string.format('%d:%02d / %d:%02d', 
          progressMin, progressSec, durationMin, durationSec))
      ui.popStyleColor()
    else
      ui.offsetCursorY(margin)
    end
    custom_ui.drawProgressBar(progressPercent / 100, vec2(ui.availableSpaceX() - margin, ui.availableSpaceY() - margin), _colorTheme, 
      function (percent)
        local newProgress = percent * state.duration
        spotify.Seek(newProgress)
        state.progress = newProgress
      end)

  ui.endGroup()

  ui.endGroup()
end

function script.windowProgressSettings(dt)

  ui.textWrapped('Use global color theme:')
  ui.sameLine()
  if ui.checkbox('##UseGlobalColor', spotify.extraSettings.useGlobalColors) then
    spotify.extraSettings.useGlobalColors = not spotify.extraSettings.useGlobalColors
  end

  if not spotify.extraSettings.useGlobalColors then
    if ui.colorButton("Widget Color Theme", spotify.extraSettings.widgetColorTheme) then
      ui.openPopup("picker_w")
    end
    ui.sameLine()
    ui.text("Pick a color theme for the widget")
  end

  if ui.beginPopup("picker_w") then
      local changed = ui.colorPicker("widget_color", spotify.extraSettings.widgetColorTheme)
      if changed then
          spotify.extraSettings.widgetColorTheme = spotify.extraSettings.widgetColorTheme
      end
      ui.endPopup()
  end

  ui.separator()

  ui.textWrapped('Show song details on progress tab:')
  ui.sameLine()
  if ui.checkbox('##ShowDetails', spotify.extraSettings.showSongDetails) then
    spotify.extraSettings.showSongDetails = not spotify.extraSettings.showSongDetails
  end

  ui.separator()
  ui.textWrapped('Show progress bar label')
  ui.sameLine()
  if ui.checkbox('##ShowProgressLabel', spotify.extraSettings.progressBarLabel) then
    spotify.extraSettings.progressBarLabel = not spotify.extraSettings.progressBarLabel
  end

  ui.separator()
  ui.textWrapped('Show progress bar background:')
  ui.sameLine()
  if ui.checkbox('##ProgressBarBackground', spotify.extraSettings.progressBarBackground) then
    spotify.extraSettings.progressBarBackground = not spotify.extraSettings.progressBarBackground
  end

  if spotify.extraSettings.progressBarBackground then
      ui.separator()
      ui.textWrapped('Higher contrast background:')
      ui.sameLine()
      if ui.checkbox('##ProgressBarBackgroundInvert', spotify.extraSettings.progressBarBackgroundInvert) then
        spotify.extraSettings.progressBarBackgroundInvert = not spotify.extraSettings.progressBarBackgroundInvert
      end
    
      
      if ui.beginPopup("picker_bg") then
          local changed = ui.colorPicker("widget_background", spotify.extraSettings.widgetColorThemeBg)
          if changed then
              spotify.extraSettings.widgetColorThemeBg = spotify.extraSettings.widgetColorThemeBg
          end
          ui.endPopup()
      end
      
      if not spotify.extraSettings.progressBarBackgroundInvert then
        ui.separator()
        if ui.colorButton("Widget Background", spotify.extraSettings.widgetColorThemeBg) then
          ui.openPopup("picker_bg")
        end
        ui.sameLine()
        ui.text("Pick a color theme for the widget background")
      end
  end

  ui.separator()
  ui.textWrapped('Song details font size:')
  local fontSize, f_changed = ui.slider('##SongDetailsFontSize', spotify.extraSettings.songDetailsFontSize, 10, 48, '%.0f')
  if f_changed then
    spotify.extraSettings.songDetailsFontSize = fontSize
  end
  ui.separator()
  ui.textWrapped('Show album art')
  ui.sameLine()
  if ui.checkbox('##ShowAlbumArt', spotify.extraSettings.showAlbumArt) then
    spotify.extraSettings.showAlbumArt = not spotify.extraSettings.showAlbumArt
  end
end

local currentAlbumIndex = 1
function script.windowAlbumSettings(dt)
  local options = {'square', 'vinyl'}
  
  -- Find current selection
  for i, option in ipairs(options) do
    if spotify.extraSettings.albumArtMode == option then
      currentAlbumIndex = i
      break
    end
  end

  ui.textWrapped('Album Art Style:')
  local newIndex, changed = ui.combo('##AlbumArtMode', currentAlbumIndex, options)
  if changed then
    currentAlbumIndex = newIndex
    spotify.extraSettings.albumArtMode = options[newIndex]
  end
end

function script.drawControls(dt)

  if ac.isWindowCollapsed('spotify_progress') or not ac.isWindowOpen('spotify_progress') then
    return
  end

  -- Only show controls when hovering near the progress_pos
  local m_pos = ui.mousePos()
  local to_pos = progress_pos + vec2(progress_size.x / 2, 4)
  local dist = m_pos:distance(to_pos)

  if dist > 250 then
    return
  end

  local state = spotify.playbackState

  if state.trackName == 'Nothing playing' then
    return
  end

  local btn_size_large = vec2(32, 32)
  local show_perc = math.min(300 - dist, 100) / 100
  local color = rgbm(1, 1, 1, show_perc)
  local padding = 10

  ui.beginGroup()
    local rev_perc = 1 - show_perc
    local cur = progress_pos + vec2(progress_size.x / 2 - (btn_size_large.x * 4), 4)
    cur = cur - vec2(0, 10 * rev_perc)

    custom_ui.drawHitTestButton(cur + vec2(0, 4), vec2(24, 24),
      function (p0, p1)
        if state.isLiked then
          ui.drawImage('controls/unlike.png', p0, p1, color)
        else
          ui.drawImage('controls/like.png', p0, p1, color)
        end
      end,
      function ()
        if state.isLiked then
          spotify.unlikeTrack()
        else
          spotify.likeTrack()
        end
      end)
    -- Move Cursor
    cur = cur + vec2(btn_size_large.x + padding, 0)

    custom_ui.drawHitTestButton(cur, btn_size_large,
      function (p0, p1)
        ui.drawImage('controls/prev.png', p0, p1, color)
      end,
      function ()
        spotify.prevTrack()
      end)
    -- Move Cursor
    cur = cur + vec2(btn_size_large.x + padding, 0)

    custom_ui.drawHitTestButton(cur, btn_size_large,
      function (p0, p1)
        if state.isPlaying then
          ui.drawImage('controls/pause.png', p0, p1, color)
        else
          ui.drawImage('controls/play.png', p0, p1, color)
        end
      end,
      function ()
        if state.isPlaying then
          spotify.pause()
          state.isPlaying = false
        else
          spotify.play()
          state.isPlaying = true
        end
      end)
    -- Move Cursor
    cur = cur + vec2(btn_size_large.x + padding, 0)

    custom_ui.drawHitTestButton(cur, btn_size_large,
      function (p0, p1)
        ui.drawImage('controls/next.png', p0, p1, color)
      end,
      function ()
        spotify.nextTrack()
      end)
    -- Move Cursor
    cur = cur + vec2(btn_size_large.x + padding + 10, 12)
    ui.setCursor(cur)

    -- Volume slider
    local volumePercent = state.volume / 100
    custom_ui.drawProgressBarHitTest(volumePercent, vec2(100, 6), color,
      function (percent)
        local newVolume = percent * 100
        volumeTarget = newVolume
        volumeChanged = true
        state.volume = newVolume
      end)

  ui.endGroup()
end
--[[
  Music Browser
]]

local SPOTIFY_GREEN = rgbm(0.11, 0.84, 0.38, 1)
-- The Music Browser stays white regardless of the app color theme, so the
-- lists keep their contrast against album-art derived colors
local PLAYLIST_TEXT = rgbm(1, 1, 1, 1)
local PLAYLIST_TEXT_DIM = rgbm(0.7, 0.7, 0.7, 1)
local PLAYLIST_TEXT_FAINT = rgbm(0.6, 0.6, 0.6, 1)
local PLAYLIST_ROW_HEIGHT = 44
local TRACK_ROW_HEIGHT = 36

local PLAYLIST_GROUPS = { 'YOUR LIBRARY', 'MADE FOR YOU', 'YOUR PLAYLISTS' }

local playlistSearch = ''
local catalogSearch = ''
local showPlaylists = false
local activeTab
local browserAccount
local scrollToTop = false
local selectedPlaylist = nil
local playlistShuffle = false
local playlistStatus = ''
local playlistStatusError = false
local playlistStatusTimer = 0

local function setPlaylistStatus(message, isError)
  playlistStatus = message
  playlistStatusError = isError
  playlistStatusTimer = 0
end

local function formatDuration(ms)
  local seconds = math.floor((ms or 0) / 1000)
  return string.format('%d:%02d', math.floor(seconds / 60), seconds % 60)
end

local function playbackResult(label, detail)
  return function(err, message)
    if err then
      setPlaylistStatus(tostring(message), true)
      ui.toast(ui.Icons.Warning, tostring(message))
      return
    end
    setPlaylistStatus('Playing '..label..(detail or ''), false)
    ui.toast(ui.Icons.Info, 'Playing '..label)
    setTimeout(function() spotify.getPlaybackState() end, 1.5)
  end
end

local function startPlaylist(playlist, startAt, label)
  if not playlist then return end
  local shuffle = playlistShuffle
  local detail
  if playlist.isLikedSongs and type(startAt) == 'string' then
    detail = ' (up to '..spotify.LikedSongsPlayBatch()..' loaded songs)'
  end
  local done = playbackResult(label, detail)
  spotify.SetShuffle(shuffle, function(shuffleErr)
    spotify.PlayPlaylist(playlist.id, startAt, function(err, message)
      if not err and shuffleErr then spotify.SetShuffle(shuffle) end
      done(err, message)
    end)
  end)
end

local function selectPlaylist(playlist)
  selectedPlaylist = playlist
  scrollToTop = true
  spotify.GetPlaylistTracks(playlist.id, false)
end

local function queueTrack(track)
  if track.pending then return end
  track.pending = true
  spotify.AddToQueue(track.trackId, function(err, message)
    track.pending = false
    setPlaylistStatus(err and message or 'Queued '..track.trackName, err)
  end)
end

local function playlistGroup(playlist)
  if playlist.isLikedSongs then return 1 end
  if playlist.isSpotifyOwned then return 2 end
  return 3
end

local function playlistMatchesSearch(playlist)
  if playlistSearch == '' then return true end
  local needle = playlistSearch:lower()
  return playlist.name:lower():find(needle, 1, true) ~= nil
    or playlist.ownerName:lower():find(needle, 1, true) ~= nil
end

local function drawPlaylistGroupHeader(label)
  local cursor = ui.getCursor()
  ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
    ui.dwriteDrawTextClipped(label, 10,
      vec2(cursor.x + 4, cursor.y + 4), vec2(cursor.x + ui.availableSpaceX() - 6, cursor.y + 18),
      ui.Alignment.Start, ui.Alignment.Center, false, PLAYLIST_TEXT_FAINT)
  ui.popDWriteFont()
  ui.offsetCursorY(22)
end

local function drawPlaylistRow(playlist)
  local isSelected = selectedPlaylist ~= nil and selectedPlaylist.id == playlist.id
  local cursor = ui.getCursor()
  local rowWidth = ui.availableSpaceX()
  local artSize = PLAYLIST_ROW_HEIGHT - 8
  local textX = cursor.x + artSize + 12
  local textRight = cursor.x + rowWidth - 6

  -- Cover
  ui.setCursor(vec2(cursor.x + 2, cursor.y + 4))
  ui.image(playlist.coverUrl ~= '' and playlist.coverUrl or 'icon.png', vec2(artSize, artSize))

  ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
    ui.dwriteDrawTextClipped(playlist.name, 14,
      vec2(textX, cursor.y + 5), vec2(textRight, cursor.y + 23),
      ui.Alignment.Start, ui.Alignment.Center, false, PLAYLIST_TEXT)
  ui.popDWriteFont()

  -- Liked Songs only learns its size once the library has been opened
  local subtitle
  if playlist.isLikedSongs and playlist.trackCount == 0 then
    subtitle = 'Your saved tracks'
  else
    subtitle = playlist.trackCount..(playlist.trackCount == 1 and ' track' or ' tracks')
    if playlist.ownerName ~= '' then
      subtitle = subtitle..'  -  '..playlist.ownerName
    end
  end

  ui.pushDWriteFont(DWRITE_FONT)
    ui.dwriteDrawTextClipped(subtitle, 11,
      vec2(textX, cursor.y + 23), vec2(textRight, cursor.y + 39),
      ui.Alignment.Start, ui.Alignment.Center, false, PLAYLIST_TEXT_DIM)
  ui.popDWriteFont()

  -- Clickable overlay on top of the whole row
  ui.setCursor(cursor)
  local clicked = ui.selectable('##playlist_'..playlist.id, isSelected,
    ui.SelectableFlags.AllowDoubleClick, vec2(rowWidth, PLAYLIST_ROW_HEIGHT))

  if ui.itemHovered() then
    ui.setTooltip(playlist.name..'\nClick to show tracks, double click to start playing')
  end

  if clicked then
    if ui.mouseDoubleClicked(ui.MouseButton.Left) then
      startPlaylist(playlist, nil, playlist.name)
    end
    if not isSelected then
      selectPlaylist(playlist)
    end
  end
end

local function drawTrackRow(track, state, mode)
  local isCurrent = mode == 'current' or (mode ~= 'queue' and track.trackId ~= '' and track.trackId == state.trackId)
  local cursor = ui.getCursor()
  local canQueue = mode ~= 'queue' and mode ~= 'current' and track.isPlayable
    and track.currently_playing_type == 'track' and track.trackId ~= ''
  local rowWidth = ui.availableSpaceX() - (canQueue and 38 or 0)
  local artSize = TRACK_ROW_HEIGHT - 8
  local artX = cursor.x + 30
  local textX = artX + artSize + 8
  local durationX = cursor.x + rowWidth - 48
  local time = track.playedAt and track.playedAt:match('^(%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d)')
  local subtitle = track.artistName
  if time then subtitle = subtitle..'  -  '..time:gsub('T', ' ')..' UTC' end

  -- Tracks Spotify can't play in this market are shown, but dimmed and inert
  local unavailable = not track.isPlayable
  local fade = unavailable and 0.35 or 1
  local titleColor = (isCurrent and SPOTIFY_GREEN or PLAYLIST_TEXT) * rgbm(1, 1, 1, fade)
  local dimColor = PLAYLIST_TEXT_DIM * rgbm(1, 1, 1, fade)
  local numberColor = (isCurrent and SPOTIFY_GREEN or PLAYLIST_TEXT_FAINT) * rgbm(1, 1, 1, fade)

  -- Album art
  local artUrl = track.albumArtUrl ~= '' and track.albumArtUrl or 'icon.png'
  ui.drawImageRounded(artUrl,
    vec2(artX, cursor.y + 4), vec2(artX + artSize, cursor.y + 4 + artSize),
    rgbm(1, 1, 1, fade), vec2(0, 0), vec2(1, 1), 3)

  ui.pushDWriteFont(DWRITE_FONT)
    -- Track number
    ui.dwriteDrawTextClipped(mode == 'current' and '' or tostring(track.position + 1), 12,
      vec2(cursor.x + 2, cursor.y), vec2(cursor.x + 24, cursor.y + TRACK_ROW_HEIGHT),
      ui.Alignment.End, ui.Alignment.Center, false, numberColor)

    -- Artist
    ui.dwriteDrawTextClipped(subtitle, 11,
      vec2(textX, cursor.y + 19), vec2(durationX - 8, cursor.y + 34),
      ui.Alignment.Start, ui.Alignment.Center, false, dimColor)

    -- Duration
    ui.dwriteDrawTextClipped(formatDuration(track.duration), 11,
      vec2(durationX, cursor.y), vec2(cursor.x + rowWidth - 6, cursor.y + TRACK_ROW_HEIGHT),
      ui.Alignment.End, ui.Alignment.Center, false, dimColor)
  ui.popDWriteFont()

  ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
    ui.dwriteDrawTextClipped(track.trackName, 13,
      vec2(textX, cursor.y + 3), vec2(durationX - 8, cursor.y + 19),
      ui.Alignment.Start, ui.Alignment.Center, false, titleColor)
  ui.popDWriteFont()

  ui.setCursor(cursor)
  local id = (mode or 'playlist')..track.position
  local readOnly = mode == 'queue' or mode == 'current'
  local clicked = ui.selectable('##song_'..id, isCurrent, ui.SelectableFlags.None, vec2(rowWidth, TRACK_ROW_HEIGHT))
  if clicked and not unavailable and not readOnly then
    if mode == nil then
      startPlaylist(selectedPlaylist, track.uri, track.trackName)
    else
      spotify.PlayTrack(track.uri, playbackResult(track.trackName))
    end
  end

  if ui.itemHovered() then
    local hint = 'Play this song now'
    if readOnly then hint = mode == 'current' and 'Now playing' or 'Upcoming in Spotify'
    elseif track.isLocal then hint = 'Local files cannot be started through Spotify'
    elseif unavailable then hint = 'Unavailable on Spotify'
    elseif not mode then hint = 'Play the playlist starting from this track' end
    ui.setTooltip(track.trackName..' - '..subtitle..'\n'..hint)
  end
  if canQueue then
    ui.sameLine()
    if ui.button((track.pending and '...' or '+')..'##queue_'..id, vec2(28, TRACK_ROW_HEIGHT)) then
      queueTrack(track)
    end
    if ui.itemHovered() then ui.setTooltip('Add to queue') end
  end
end

local function drawPlaylists()
  activeTab = 'playlists'
  local state = spotify.playbackState
  local playlists = spotify.playlists

  -- Load the list the first time the window is shown
  if not playlists.loaded and not playlists.loading and playlists.error == '' then
    spotify.GetPlaylists(false)
  end

  -- Toolbar
  if ui.button('Refresh', vec2(70, 24)) then
    selectedPlaylist = nil
    spotify.GetPlaylists(false)
  end

  ui.sameLine()
  ui.setNextItemWidth(math.max(80, ui.availableSpaceX() - 90))
  playlistSearch = ui.inputText('Search playlists', playlistSearch,
    bit.bor(ui.InputTextFlags.Placeholder, ui.InputTextFlags.ClearButton))

  ui.sameLine()
  if ui.checkbox('Shuffle', playlistShuffle) then
    playlistShuffle = not playlistShuffle
  end
  if ui.itemHovered() then
    ui.setTooltip('Shuffle the playlist when starting playback')
  end

  ui.separator()

  local paneHeight = ui.availableSpaceY()
  if paneHeight < 40 then return end
  local leftWidth = math.clamp(ui.availableSpaceX() * 0.42, 150, 320)

  -- Playlists
  ui.childWindow('spotifyPlaylistsPane', vec2(leftWidth, paneHeight), true, function()
    if playlists.error ~= '' then
      ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 0.35, 0.35, 1))
      ui.textWrapped(playlists.error)
      ui.popStyleColor()
      return
    end

    if #playlists.items == 0 then
      ui.textWrapped(playlists.loading and 'Loading playlists...' or 'No playlists found on your account.')
      return
    end

    local shown = 0
    local lastGroup = nil
    for _, playlist in ipairs(playlists.items) do
      if playlistMatchesSearch(playlist) then
        local group = playlistGroup(playlist)
        if group ~= lastGroup then
          lastGroup = group
          drawPlaylistGroupHeader(PLAYLIST_GROUPS[group])
        end
        shown = shown + 1
        drawPlaylistRow(playlist)
      end
    end

    if shown == 0 then
      ui.textWrapped('No playlist matches "'..playlistSearch..'".')
    end

    if playlists.hasMore then
      ui.separator()
      if playlists.loading then
        ui.text('Loading...')
      elseif ui.button('Load more ('..playlists.fetched..'/'..playlists.total..')', vec2(ui.availableSpaceX(), 24)) then
        spotify.GetPlaylists(true)
      end
    end
  end)

  ui.sameLine()

  -- Tracks of the selected playlist
  local tracks = spotify.playlistTracks
  ui.childWindow('spotifyPlaylistTracksPane', vec2(ui.availableSpaceX(), paneHeight), true, function()
    if scrollToTop then
      ui.setScrollY(0, false, false)
      scrollToTop = false
    end
    if not selectedPlaylist then
      ui.textWrapped('Select a playlist to see its tracks.')
      ui.newLine()
      ui.textWrapped('Double click a playlist to start it from the top, or click any track to start the playlist from that song.')
      return
    end

    local paneWidth = ui.availableSpaceX()
    local cursor = ui.getCursor()
    local headerArt = 46

    ui.image(selectedPlaylist.coverUrl ~= '' and selectedPlaylist.coverUrl or 'icon.png', vec2(headerArt, headerArt))

    ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
      ui.dwriteDrawTextClipped(selectedPlaylist.name, 15,
        vec2(cursor.x + headerArt + 10, cursor.y + 2), vec2(cursor.x + paneWidth - 6, cursor.y + 22),
        ui.Alignment.Start, ui.Alignment.Center, false, PLAYLIST_TEXT)
    ui.popDWriteFont()

    ui.setCursor(vec2(cursor.x + headerArt + 10, cursor.y + 24))
    if ui.button(playlistShuffle and 'Shuffle Play' or 'Play', vec2(100, 22)) then
      startPlaylist(selectedPlaylist, nil, selectedPlaylist.name)
    end

    ui.sameLine()
    ui.pushStyleColor(ui.StyleColor.Text, PLAYLIST_TEXT_DIM)
    ui.text(tracks.fetched..'/'..(tracks.loaded and tracks.total or selectedPlaylist.trackCount)..' loaded')
    ui.popStyleColor()

    ui.setCursor(vec2(cursor.x, cursor.y + headerArt + 6))
    ui.separator()

    if tracks.error ~= '' then
      ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 0.35, 0.35, 1))
      ui.textWrapped(tracks.error)
      ui.popStyleColor()
      if ui.button('Retry') then spotify.GetPlaylistTracks(selectedPlaylist.id, tracks.fetched > 0) end
      return
    end

    if #tracks.items == 0 and not tracks.hasMore then
      ui.textWrapped(tracks.loading and 'Loading tracks...' or 'This playlist is empty.')
      return
    end

    for _, track in ipairs(tracks.items) do
      drawTrackRow(track, state)
    end

    if tracks.hasMore then
      ui.separator()
      if tracks.loading then
        ui.text('Loading...')
      elseif ui.button('Load more ('..tracks.fetched..'/'..tracks.total..')', vec2(ui.availableSpaceX(), 24)) then
        spotify.GetPlaylistTracks(selectedPlaylist.id, true)
      end
    end
  end)
end

local headings = { track = 'SONGS', album = 'ALBUMS', artist = 'ARTISTS', playlist = 'PLAYLISTS' }

local function drawContextResult(row, index)
  local cursor = ui.getCursor()
  local width = ui.availableSpaceX()
  local playlist = row.kind == 'playlist'
  local textRight = cursor.x + width - (playlist and 80 or 10)
  ui.image(row.coverUrl ~= '' and row.coverUrl or 'icon.png', vec2(36, 36))
  ui.pushDWriteFont(DWRITE_FONT..';Weight=Bold;')
  ui.dwriteDrawTextClipped(row.name, 14, vec2(cursor.x + 46, cursor.y),
    vec2(textRight, cursor.y + 20), ui.Alignment.Start, ui.Alignment.Center, false, PLAYLIST_TEXT)
  ui.popDWriteFont()
  local subtitle = row.kind:sub(1, 1):upper()..row.kind:sub(2)
  if row.ownerName ~= '' then subtitle = subtitle..'  -  '..row.ownerName end
  ui.pushDWriteFont(DWRITE_FONT)
  ui.dwriteDrawTextClipped(subtitle, 11, vec2(cursor.x + 46, cursor.y + 20),
    vec2(textRight, cursor.y + 36), ui.Alignment.Start, ui.Alignment.Center, false, PLAYLIST_TEXT_DIM)
  ui.popDWriteFont()
  ui.setCursor(cursor)
  if ui.selectable('##context_'..index, false, ui.SelectableFlags.None, vec2(width - (playlist and 76 or 0), 36)) then
    spotify.PlayContext(row.uri, nil, playbackResult(row.name))
  end
  if ui.itemHovered() then ui.setTooltip('Play '..row.name) end
  if playlist then
    ui.sameLine()
    if ui.button('Open##playlist_'..index, vec2(66, 36)) then
      selectPlaylist(row)
      showPlaylists = true
    end
  end
end

local function showListMessage(list, empty)
  if list.loading and #list.items == 0 and not list.current then
    ui.text('Loading...')
  elseif list.error ~= '' then
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 0.4, 0.4, 1))
    ui.textWrapped(list.error)
    ui.popStyleColor()
  elseif #list.items == 0 and not list.current then
    ui.textWrapped(empty)
  else
    return false
  end
  return true
end

local function drawSearch()
  activeTab = 'search'
  ui.setNextItemWidth(math.max(80, ui.availableSpaceX() - 90))
  local changed, enter
  catalogSearch, changed, enter = ui.inputText('Songs, playlists, albums or artists', catalogSearch,
    bit.bor(ui.InputTextFlags.Placeholder, ui.InputTextFlags.ClearButton))
  ui.sameLine()
  if ui.button('Search', vec2(78, 24)) or enter or (changed and catalogSearch == '') then
    spotify.Search(catalogSearch)
  end
  local list = spotify.search
  if not list.query then
    ui.textWrapped('Search Spotify and click a result to play it. Use + to add a song to your queue.')
    return
  end
  if list.offset > 0 or list.hasMore then
    if list.offset > 0 then
      if ui.button('Previous') then spotify.Search(list.query, list.offset - list.step) end
      ui.sameLine()
    end
    ui.text('Page '..(1 + list.offset / list.step))
    if list.hasMore then
      ui.sameLine()
      if ui.button('Next') then spotify.Search(list.query, list.offset + list.step) end
    end
  end
  if showListMessage(list, 'No results for "'..list.query..'".') then return end
  ui.childWindow('spotifyResults', vec2(ui.availableSpaceX(), ui.availableSpaceY()), true, function()
    if list.resetScroll then
      ui.setScrollY(0, false, false)
      list.resetScroll = false
    end
    local last
    for index, row in ipairs(list.items) do
      local heading = row.best and 'BEST MATCH' or headings[row.kind]
      if heading ~= last then drawPlaylistGroupHeader(heading) end
      last = heading
      if row.kind == 'track' then
        drawTrackRow(row, spotify.playbackState, row.best and 'best' or 'search')
      else
        drawContextResult(row, index)
      end
    end
  end)
end

local function drawQueue()
  local list = spotify.queue
  local changed = list.trackId ~= spotify.playbackState.trackId or list.dirty
  if ui.button('Refresh', vec2(76, 24)) or activeTab ~= 'queue'
      or (list.error == '' and (changed or os.time() - (list.updated or 0) >= 30)) then
    spotify.GetQueue()
  end
  activeTab = 'queue'
  if list.current or #list.items > 0 then
    ui.sameLine()
    ui.text(list.loading and 'Refreshing...' or 'Playback order on your Spotify device')
  end
  if showListMessage(list, 'Your queue is empty. Start playback on a Spotify device.') then return end
  ui.childWindow('spotifyQueue', vec2(ui.availableSpaceX(), ui.availableSpaceY()), true, function()
    if list.current then
      drawPlaylistGroupHeader('NOW PLAYING')
      drawTrackRow(list.current, spotify.playbackState, 'current')
    end
    drawPlaylistGroupHeader('UP NEXT')
    if #list.items == 0 then ui.text('No upcoming tracks.') end
    for _, song in ipairs(list.items) do drawTrackRow(song, spotify.playbackState, 'queue') end
  end)
end

local function drawRecent()
  local list = spotify.recent
  if ui.button('Refresh', vec2(76, 24)) or activeTab ~= 'recent'
      or (list.error == '' and os.time() - (list.updated or 0) >= 60) then
    spotify.GetRecentlyPlayed()
  end
  activeTab = 'recent'
  ui.sameLine()
  ui.text(list.loading and 'Refreshing...' or 'Click a song to replay it or + to queue it.')
  if showListMessage(list, 'No recently played songs found.') then return end
  ui.childWindow('spotifyRecent', vec2(ui.availableSpaceX(), ui.availableSpaceY()), true, function()
    for _, song in ipairs(list.items) do drawTrackRow(song, spotify.playbackState, 'recent') end
  end)
end

-- Keep the original CSP window ID and callback for existing shortcuts and layouts.
function script.windowPlaylists(dt)
  local config = spotify.getOauthConfig()
  if browserAccount ~= spotify.playlists then
    browserAccount = spotify.playlists
    activeTab, selectedPlaylist, showPlaylists = nil, nil, false
    playlistSearch, catalogSearch, playlistStatus = '', '', ''
  end
  if config.refreshToken == '' or config.accessToken == '' then
    ui.textWrapped('Open Spotify Now Playing settings and authorize Spotify to use the Music Browser.')
    return
  end
  updateState(dt)
  if playlistStatus ~= '' then
    playlistStatusTimer = playlistStatusTimer + dt
    if playlistStatusTimer > 6 then
      playlistStatus = ''
    else
      ui.pushStyleColor(ui.StyleColor.Text, playlistStatusError and rgbm(1, 0.35, 0.35, 1) or SPOTIFY_GREEN)
      ui.textWrapped(playlistStatus)
      ui.popStyleColor()
    end
  end
  ui.tabBar('spotifyBrowser', function()
    local flags = showPlaylists and ui.TabItemFlags.SetSelected or ui.TabItemFlags.None
    showPlaylists = false
    ui.tabItem('Playlists', flags, drawPlaylists)
    ui.tabItem('Search', drawSearch)
    ui.tabItem('Queue', drawQueue)
    ui.tabItem('Recently Played', drawRecent)
  end)
end
