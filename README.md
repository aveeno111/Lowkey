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

Select the folder button beside **Your library** to make a folder and choose what goes in it. You can also drag a playlist onto a folder, or right-click it and use **Move to folder**. Folders are kept on this Mac, because Spotify doesn't share the ones made in its own app.

The home page's mixes are put together by Lowkey from your top songs, favourite artists and liked songs. They refresh about twice a day. Spotify does not share its own recommendation playlists with other apps.

Lowkey remembers the last song, how far in you were and what it was playing from. When you open it again, press play to carry on. This is kept on this Mac. If the player loses its connection, for example after a long sleep, Lowkey reconnects by itself.

## Charts
**Charts** shows the 100 most played songs worldwide or in one of 68 countries, and popular songs by genre. The charts come from Deezer, because Spotify doesn't share its own with other apps. Each song is then looked up on your Spotify account and plays from there. Playing a chart lines up the next 30 songs. Songs that Spotify doesn't have are dimmed.

## Radio
**Radio** plays live stations from around the world. Pick a country or genre, or search by name, and select a station's star to keep it at the top. Next and Previous move between stations. When a station says which song is on and Spotify has it, the heart and the right-click menu work on that song.

The list comes from [Radio Browser](https://www.radio-browser.info), a free public directory that includes some iHeartRadio stations. Lowkey isn't connected to iHeart. Playing a station connects straight to its own server, some of which don't use encryption, and logos load from the stations' own sites. Each play adds one to that station's count in the directory. Pausing disconnects, so playing again joins the live broadcast.

## Songs
Right-click a song and choose **Similar songs** for up to 50 songs like it. They come from [ListenBrainz](https://listenbrainz.org), which knows what people play together, and from Deezer. The song's title and artist are sent there.

Lowkey is dark by default. **Settings, Appearance** has a light mode.

Artist pages show how often each song has been streamed on Spotify. Spotify doesn't share those numbers with other apps, so they come from [kworb.net](https://kworb.net), which updates them daily for about 3,000 of the biggest artists. Opening an artist's page sends that artist's Spotify ID there.

Select Lowkey's icon in the menu bar for a small player that works without opening the window.

Right-click any song, including the one in the player bar, to queue it, add it to a playlist, or go to its artist or album. Select an artist's name under any song to open their page. Changing playlists needs a permission older versions didn't ask for, so sign in again after updating. Long titles slide along in the player, and in lists while you point at them.

## Lyrics
Select the speech bubble in the player bar, or press Cmd-L. Words light up as they are sung, and clicking a line jumps to it. Lyrics come from [LRCLIB](https://lrclib.net), an open library. While lyrics are open, the title, artist and length of each song are sent there. Many popular songs have a time for every word. For the rest Lowkey has a time for each line and estimates the words in between. When several people have timed the same song, Lowkey compares their files and uses the timing they agree on.

## Your own music
Open Settings, find **On this Mac** and choose **Import** to add folders or songs (MP3, M4A, AAC, FLAC, WAV, AIFF). The files stay where they are and are never uploaded.

## DJ
Select **DJ** in the sidebar. It plays short sets, says what's coming, and mixes your music with artists who aren't in your library. Sets come from six shows: Door to Door, Strangers, Side by Side, Homecoming, Fresh Ink and Chart Watch. One set follows another until you turn it off or play something else, and it stays on if you close Lowkey and open it again.

New artists come from the records your favourite artists share with other people, such as compilations, soundtracks and guest spots, and from the genre charts closest to your library. To know who is new to you, Lowkey reads your top songs, your 1,500 most recent liked songs and your own playlists about once a week, so the first start can take a little while. The results stay on this Mac.

**How often the DJ talks**, in Settings, goes from every 5 songs to never. Choose the voice in Settings. ElevenLabs voices (Jessica is the default) need your own API key, pasted in Settings or saved as `ELEVENLABS_API_KEY` in a `.env` file in `~/Library/Application Support/Lowkey` or beside `Lowkey.app`, and the DJ's lines are sent to ElevenLabs. Without a key, the DJ uses a simpler voice. The voices made on this Mac use the open Kokoro model and run on your Mac; see `Voice/ABOUT.txt` for sources and licences.

## Audio settings
Under Settings, **Fade between songs** and **DJ volume** work for everything. **Equaliser**, **Even out volume** and **Mono audio** work only for songs on this Mac, because Spotify gives other apps nothing but a volume control.

## While gaming
Close the window (Cmd-W). The interface is thrown away while music and Discord carry on. Use the menu bar icon or your media keys to control playback.

## Build
Install Xcode, then run `./build.sh` and open `Lowkey.app`. After a rebuild, sign in to Spotify again.

The Kokoro voice files are not in this repository because the model is over GitHub's file size limit. Lowkey works without them: the DJ uses ElevenLabs if you add a key, or a Mac voice. `Voice/ABOUT.txt` says where the files come from. They go in `Voice/bin`, `Voice/lib` and `Voice/model` before building.

`Lowkey.app/Contents/MacOS/Lowkey --demo` opens it with sample data and no account.

## Note
Lowkey is for personal use. Spotify's developer rules restrict publishing apps that replace its own player.

## Licence
MIT, see `LICENSE`. The optional Kokoro voice files have their own licences, listed in `Voice/ABOUT.txt`.
