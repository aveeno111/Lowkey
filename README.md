# Lowkey

A small native Mac music player that plays from your own Spotify account. It is an independent app with its own design, not made or endorsed by Spotify.

## Requirements
- macOS 14 or later
- Spotify Premium (Spotify requires it for playback in other apps)

## Set up Spotify (once)
1. Open https://developer.spotify.com/dashboard, sign in and create an app.
2. Add the redirect URI `lowkey-player://callback`, and tick **Web API** and **Web Playback SDK**.
3. Copy the Client ID into Lowkey and choose **Sign in with Spotify**. You do not need the client secret.

Your password is only ever entered on Spotify's own page. Lowkey keeps a renewable sign-in token in your Mac's Keychain.

## Set up Discord (optional, once)
1. Open https://discord.com/developers/applications and create an application. Its name appears on your Discord activity card, with the song title and artist.
2. Paste its Application ID into Lowkey under Settings.
3. Keep the Discord desktop app open. Activity sharing must be on in Discord's settings.

If Spotify is also linked in Discord under Connections, Discord may show a second Spotify status.

## Pins and home
Point at a playlist or album in the sidebar and select its pin to keep it at the top. Right-click a pin to move it up or down.

The home page's mixes are put together by Lowkey from your top songs, favourite artists and liked songs. They refresh about twice a day. Spotify does not share its own recommendation playlists with other apps.

## Your own music
Open **On this Mac** in the sidebar and choose **Import** to add folders or songs (MP3, M4A, AAC, FLAC, WAV, AIFF). The files stay where they are and are never uploaded.

## Your host
**Let your host pick** on the home page plays sets of up to five songs from your mixes and introduces each set out loud. Choose the voice in Settings. ElevenLabs voices (Jessica is the default) need your own API key, pasted in Settings or saved as `ELEVENLABS_API_KEY` in a `.env` file in `~/Library/Application Support/Lowkey` or beside `Lowkey.app`, and the host's lines are sent to ElevenLabs. Without a key, the host uses a simpler voice. The voices made on this Mac use the open Kokoro model and run on your Mac; see `Voice/ABOUT.txt` for sources and licences.

## Audio settings
Under Settings, **Fade between songs** and **Host volume** work for everything. **Equaliser**, **Even out volume** and **Mono audio** work only for songs on this Mac, because Spotify gives other apps nothing but a volume control.

## While gaming
Close the window (Cmd-W). The interface is thrown away while music and Discord carry on. Use the menu bar icon or your media keys to control playback.

## Build
Install Xcode, then run `./build.sh` and open `Lowkey.app`. After a rebuild, sign in to Spotify again.

The Kokoro voice files are not in this repository because the model is over GitHub's file size limit. Lowkey works without them: the host uses ElevenLabs if you add a key, or a Mac voice. `Voice/ABOUT.txt` says where the files come from. They go in `Voice/bin`, `Voice/lib` and `Voice/model` before building.

`Lowkey.app/Contents/MacOS/Lowkey --demo` opens it with sample data and no account.

## Note
Lowkey is for personal use. Spotify's developer rules restrict publishing apps that replace its own player.

## Licence
MIT, see `LICENSE`. The optional Kokoro voice files have their own licences, listed in `Voice/ABOUT.txt`.
