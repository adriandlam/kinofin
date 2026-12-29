# Changelog

## 0.1.0 - 2026-12-29

The first beta of Kinofin, a free and open-source Jellyfin client for iPhone, iPad and Mac. The Mac app comes next.

### Library

- All your Jellyfin servers in one library, with each title listed once.

### Playback

- Original quality, with Dolby Vision, HDR and styled subtitles (plain ones in HDR for now).
- Skip intros, recaps and credits where your server marks them.

### Downloads

- Watch offline on iPhone, iPad and Mac, with the next episodes of a show kept ready.

### Devices

- Use your iPhone as a remote for the Mac, and move what's playing from one device to another.

### Integrations

- Request movies and shows through Seerr.
- Scrobble to Trakt, and use your watchlist, lists and ratings. So far only invited people can sign in to Trakt.

### Not yet

- Live TV and an app for your TV. Both are planned.

### Integrations

- Improved Play On: until your TV starts, Now Playing shows the title with a spinner, and Kinofin says so if it doesn't start. (#8)
- Improved genre rows on Home when most of a genre is in a hidden library. (#8)
- Improved original downloads: picture subtitles inside an MKV no longer come down a second time. (#8)

### General

- Improved films on the Mac over a hotspot: far less is loaded ahead. (#5)
- Improved battery use of films started from Home on iPhone and iPad. (#5)
- Improved going back to Home: rows you added and the first film are no longer loaded again. (#5)
- Improved starting with Trakt: Kinofin asks for less when your Watchlist is empty or you rated many episodes. (#5)
- Improved picture subtitles: they stay on screen when the quality changes, and are no longer downloaded again. (#7)
- Improved the Watchlist and Trakt lists on iPhone and iPad: Seerr is no longer asked about your requests when every title is already in your library. (#7)
- Improved downloading a season on the Mac: the show's details and pictures are fetched once instead of once per episode. (#7)
- Improved Home's genre rows: a server with a library you just hid is asked once instead of up to eleven times. (#7)

### Bug fixes

- Fixed Play On and the remote's buttons with Jellyfin's own apps on a TV or in a browser. (#8)
- Fixed a downloaded movie starting over without a connection when iOS had closed Kinofin while it was paused. (#8)
- Fixed Lock Screen ending and the brightness jumping back when the next episode starts. (#8)
- Fixed the loading screen staying away when you play something else while a movie is in Picture in Picture. (#8)
- Fixed "No Movies" showing for a moment after you hide a library. (#8)
- Fixed Library's shelves staying away when a server came back. (#8)
- Fixed a synopsis showing in the touch and hold menu although Hide Spoilers is on. (#8)
- Fixed Discover and Search saying "Requested" after you cancel a request. (#8)
- Fixed a request that you cancelled and made again on another device staying out of Requests. (#8)
- Fixed a request that Radarr or Sonarr didn't take having no Cancel Request. (#8)
- Fixed a double tap on Continue sending an empty password when you add a server. (#8)
- Fixed Kinofin Remote saying that a playing device isn't available right after a start. (#8)
- Fixed Continue Watching without a server showing two episodes of the same show. (#8)
- Fixed the watched tick on a season in Downloads that is still arriving. (#8)
- Fixed a film going on over cellular in full when Wi-Fi and cellular have the same quality limit. (#4)
- Fixed a jump on the timeline that was lost while another sound was loading. (#4)
- Fixed Resume Watching starting the wrong film with no server in reach. (#4)
- Fixed a rare case where signing out, or leaving Kinofin on an iPad that other devices can control, could stop the Jellyfin server. (#6)
- Fixed Cancel Request on a title that was requested through another Seerr before. (#6)
- Fixed a film starting by itself in place of the one chosen after it. (#6)
- Fixed Explore on the Mac showing empty rows after Seerr was disconnected. (#6)
- Fixed deleted films staying in the iPhone's search. (#6)
- Fixed Trakt lists on the Mac's Home that kept a film taken off the list. (#6)
