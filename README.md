# Spotify Now Playing Lua App for Assetto Corsa CSP

Display current Spotify track information and control in Assetto Corsa.

https://github.com/user-attachments/assets/fad691bc-b005-4a79-ae81-aca7c9de8487

# Download

[![Download](https://img.shields.io/badge/Download-Latest-blue)](https://github.com/neonoxd/ac-spotify-nowplaying-lua/releases/latest)

## Features

- **Track Display**: Shows current track information with album art
- **Show Spotify Link**: Enable in settings to show copyable track URL to share
- **Track Controls**: Change tracks, volume, seek, like/unlike songs
- **Music Browser** opens in a separate window. Right-click play/pause in the main widget or select Music Browser from the CSP app list.
- **Automatic token refresh** keeps your session active while your Spotify authorization is valid.

## Music Browser in v1.3.0

| Tab | How to use it |
| --- | --- |
| Playlists | Browse Liked Songs and your own or followed playlists. Double-click a playlist to play it, or click a song to start there. Use Shuffle to change the playback order. |
| Search | Enter a song, playlist, album or artist and press Enter or Search. Click a result to play it. Use Open on a playlist to see its songs. |
| Queue | See what's playing and what's up next. The list refreshes when the track changes and periodically while visible. Use Refresh to check immediately. |
| Recently Played | Replay any of your last 50 songs, including songs played outside Assetto Corsa. Times are shown in UTC. |

Click **+** beside a song in Playlists, Search or Recently Played to queue it without interrupting playback.

### Upgrading from Playlist Starter

Keep your existing Spotify developer app and credentials. The browser tries the current Spotify endpoints first and can switch to older playlist and library endpoints when needed. Search still works if Spotify omits or rejects the best match option.

To enable **Recently Played** on an existing sign-in, open Spotify Now Playing settings, click **Clear Authentication**, then authorize again. This grants `user-read-recently-played`. You can keep using the other tabs with their existing permissions.

## Setup

1. **Get Spotify API Credentials**
   - Visit https://developer.spotify.com/dashboard
   - Create a new app
   - When asked "Which API/SDKs are you planning to use?" Make sure to check **Web API**
   - Copy your Client ID and Client Secret
   - Add `http://127.0.0.1:9876/callback` redirect URI under Basic Information

2. **Configure the app**
   - Open `settings.ini`
   - Enter your Client ID and Client Secret
   - Save the file

3. **Authenticate**
   - Open the app settings in Assetto Corsa
   - Click "Generate Auth URL"
   - Click "Open Auth URL in Browser"
   - Log in and authorize your app
   - You should be authenticated automatically
   - Otherwise you have to copy the auth code from the browser (the part after `&code=` in the URL)
        - Paste it into `Auth Code` field
        - Click `Exchange Code for Token` to authenticate

## Troubleshooting

- **Auth fails**: Check your Client ID and Client Secret in `settings.ini`
- **Invalid Auth Code**: If you are doing manual authentication you need to enter the auth code quickly otherwise it expires
- **No track info**: Make sure Spotify is playing and the API credentials are correct
- **Missing playlist access** — If you signed in before v1.2.0, clear authentication and authorize again to grant playlist access.
- **Playlist unavailable** — Spotify can restrict access to editorial and private playlists. You can still try Play from the playlist header.
- **Playlist won't start**: Starting playback needs Spotify Premium and a device Spotify knows about - open Spotify on your phone or PC once, then try again

## Support
You can report issues over on overtake.gg https://www.overtake.gg/downloads/spotify-now-playing-lua-app.82575/

Or by opening Github [Issues](https://github.com/neonoxd/ac-spotify-nowplaying-lua/issues) 

## Special thanks
- Ligneel: Help with oauth/webserver simplification
- DaZD: Progress bar workaround for CSP 0.3.0-preview302
