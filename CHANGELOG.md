# Changelog

## 0.1.0 - 2027-01-02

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

### Playback

- Added the age range question that the law has every app ask in California and Texas. Kinofin doesn't use the answer. (#11)
- Improved how soon a movie starts over a slow or distant connection. (#11)
- Improved Play right after opening Kinofin: with two servers, it no longer waits as long for one that doesn't answer. (#11)
- Improved Play on a downloaded show away from home: it starts after 4 seconds instead of 14 when the server doesn't answer. (#11)

### Library

- Added live TV: your server's channels with what's on now and next, on iPhone, iPad and Mac. (#10)
- Improved how soon a movie starts when the server can't convert it. (#10)
- Improved the switch to the next episode on the Mac: it is there at once, also on a slow connection. (#10)
- Improved returning to a movie after locking the iPhone or iPad: the sound plays on, and the picture joins it. (#10)
- Improved picking another quality on servers that convert slowly: the picture runs on until the new one is there. (#10)
- Improved how soon HEVC movies in an MP4 tagged "hev1" start and jump, on the Mac and in HDR on iPhone and iPad. (#10)
- Improved the tab bar on iPhone: it opens again as soon as you scroll back. (#10)
- Improved Kinofin on busy servers: an administrator's iPhone no longer receives everybody's playback all the time. (#10)
- Improved downloads over a VPN on iPhone and iPad: after a dropped connection they go on within a second or two instead of half a minute. (#10)
- Improved Home: a title that arrives while Kinofin is open shows up by itself. (#12)
- Improved hiding a large library: the server's other titles are back in about half the time. (#12)
- Improved opening Kinofin while one of your servers is off: the others are asked once instead of five times. (#12)
- Improved Search: a tap on a recent search asks your servers at once. (#12)
- Improved Request: its choices are ready sooner when Seerr has both Radarr and Sonarr. (#12)
- Improved the page of a title you've requested. Tap its status for another quality, Seerr, or to cancel the request. (#12)
- Improved requests whose download is paused. They say so. (#12)
- Improved keeping episodes downloaded. One number in Settings counts for every show you keep. (#12)
- Improved show pages on iPhone and iPad, which load the pictures of the episodes near you instead of the whole season's. (#13)

### Integrations

- Improved Play On: until your TV starts, Now Playing shows the title with a spinner, and Kinofin says so if it doesn't start. (#8)
- Improved genre rows on Home when most of a genre is in a hidden library. (#8)
- Improved original downloads: picture subtitles inside an MKV no longer come down a second time. (#8)
- Improved a request's page, which now follows its download while it is open and leads to the movie or show once it has arrived. (#14)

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

- Fixed a quality that could stand twice in the player's Quality menu. (#11)
- Fixed a movie closing with "Can't Play" after you picked a lower quality on a server that can't convert video. It plays on now. (#10)
- Fixed a wait of two or three seconds after picking another quality on the Mac. (#10)
- Fixed Original being offered again right after a lower quality was picked. (#10)
- Fixed movies whose sounds don't name their language starting with a fuller sound instead of the file's own default. (#10)
- Fixed movies starting with a commentary when the file marks it as the default sound. (#10)
- Fixed a requested title's page putting its buttons on two rows while the title downloads. (#10)
- Fixed other devices showing the Mac as playing nothing for a few seconds when one movie or episode took over from another. (#10)
- Fixed TVs missing in Play On when Jellyfin was opened on them after Kinofin. (#10)
- Fixed Play On and Siri leaving out a TV that had been at its home screen for a while. (#10)
- Fixed Play On when you send several titles before the TV has started the first. (#10)
- Fixed Play On showing nothing of a title sent to a TV that already plays something, until the TV had changed over. (#10)
- Fixed moving a title to a Mac or iPad: it no longer plays on both devices when that one picks another copy, such as the other server's or the 4K file. (#10)
- Fixed moving a title to another device pausing or stopping another one that had been started on the first device meanwhile. (#10)
- Fixed the volume of a TV that went on moving for seconds after you had set it in Now Playing, on a slow connection. (#10)
- Fixed Now Playing saying that Jellyfin in a browser didn't respond after its volume was set to the level it already had. (#10)
- Fixed the remote reconnecting without end while a long queue plays in Jellyfin's web player. (#10)
- Fixed the Lock Screen's card for what plays on another device not appearing on a slow connection. (#10)
- Fixed Play doing nothing on a page that a link had opened while "Can't Play" was showing. (#10)
- Fixed a downloaded movie or episode going back to its old place when it was opened again right after closing it away from home. (#10)
- Fixed downloads started with Download Now waiting for Wi-Fi again after Kinofin was closed. (#10)
- Fixed subtitles of a download that went on over cellular after Wi-Fi Only was switched on. (#10)
- Fixed a downloaded movie's sound and subtitles getting wrong names after its file was replaced on the server. (#10)
- Fixed a deleted download leaving part of its file on the iPhone or iPad. (#10)
- Fixed a movie or episode finished with no server losing its watched mark when it was opened again before the server was back. (#10)
- Fixed Home keeping a finished episode in Continue Watching while the next one plays in Picture in Picture. (#10)
- Fixed a title's page saying Play instead of Resume while the title plays in Picture in Picture. (#10)
- Fixed Request doing nothing for movies when Seerr has no default Radarr server. (#10)
- Fixed Movies saying its library is hidden while a server is away. (#10)
- Fixed words cut off on iPad at the largest text sizes. (#10)
- Fixed new titles staying out of sight on Home after a row had been swiped. (#12)
- Fixed titles missing from the front of Library's Recently Added when another server had them already. (#12)
- Fixed Home showing a movie from a hidden library for a moment after it arrived. (#12)
- Fixed MKV movies that stopped with "couldn't start this title" when the server failed for one of the two players. (#12)
- Fixed buttons that turned grey while they were working. (#12)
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
