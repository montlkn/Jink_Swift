# Changelog

Source of truth for the published changelog artifact:
https://claude.ai/artifact/4diA6jjkQ4TLbKbP76ZNf1

Entries are grouped by date, newest first. Each line is a commit translated
out of commit-speak into what it means for someone using the app.

## How this file stays current

1. `.github/workflows/changelog.yml` runs on every push to `master`. It
   appends each new commit's sha/date/subject to `docs/changelog-state.json`
   under `commits`. This part is fully automatic and never misses a commit.
2. A scheduled Claude routine (set up separately, since routines can't
   trigger on raw GitHub push events, only on a schedule/API call/PR/release)
   periodically checks `docs/changelog-state.json` for pending commits,
   writes a plain-language line for each one in the same voice as the
   entries below, inserts them into this file under the right date heading
   (newest date on top), updates the published artifact to match, then
   clears the `commits` array back to `[]` and pushes.
3. Commits whose subject contains `[skip changelog]` (the workflow's own
   bookkeeping commits) are never included.
4. A day with many small same-feature commits (a redesign sprint, an
   afternoon of UI polish) gets grouped into a handful of themed entries
   instead of one bullet per commit — the raw commit list in
   `docs/changelog-state.json`'s history is still the exact record.

## Oct 14, 2026

- **Fix:** Search questions keep story results in order. Fixed search sometimes burying story results under building results when you asked a question, and trimmed the example search hints down to ones that are actually tested.
- **Fix:** AR labels readable up close. AR pin cards for nearby buildings no longer blur together up close, show "HERE" instead of "0 FT" right on top of a building, and buildings with several entrances now show their address range in the right order.
- **Fix:** Kit's search answers cite places correctly again. Fixed Kit's search answers accidentally stripping out the place names it was citing, tightened its prompt to stay grounded in the actual results, and search history rows now show a real street photo instead of a book icon.
- **Fix:** Stuck photo thumbnails show a placeholder. A photo that fails to load now shows a placeholder after 6 seconds instead of spinning forever.

## Oct 13, 2026

- **New:** Everyone gets spot tags, Tonight, and Walk these. These were tester-only features; they're now on for everyone ahead of the TestFlight relaunch.
- **New:** Search streams results live. Results show a fast first pass immediately, then upgrade to the full answer, with a progress line on the search bar, pins dropping onto the map one by one, and rows animating into their final order.
- **New:** Search handles dead ends and topics better. A search with no results now shows Kit's answer or a clear "nothing found" instead of a blank map; topic searches keep a story-first order, with Kit citing specific places in a short answer, but only when you're actually asking something.
- **New:** Search bar redesigned. Lighter and smaller, with a thinner outline and hints that type themselves out, matching what testers asked for.
- **New:** Map controls repositioned. The +/locate buttons now center on the orb, the Key and story tab are square and no longer overlap, and a new Saved chip filters the map to just your collected, liked, and want-to-see places.
- **New:** Collected buildings stand out on the map. They now show as their own sticker cutout instead of a plain pin.
- **New:** Passport's stat row shows Routes and Kit-answer counts instead of repeating Collected, which already has its own strip.
- **Fix:** Back-swipe made more reliable, and screen headers now fade into the page instead of ending at a hard line.
- **Fix:** AR scanning stays mounted when you change zoom, instead of flashing black; zoomed-in post mode has its own clean path into the post composer.
- **New:** Spots can carry a custom tag, and the route summary card now matches the app's sheet style.
- **Fix:** Sheet polish. Photos attach immediately when you add them, spacing above photo-less sheets was fixed, and an oversized photo can no longer stretch a sheet wider than the screen.
- **Internal:** Build fixes and tracking cleanup, including renaming an analytics key and restoring two route views lost in the restyle.

## Oct 11, 2026

- **New:** Scan adapts to your zoom. 1x stays in AR mode, 0.5x is a plain wide camera that still shows building cards, and zooming in past 1x switches to post mode with pinch-to-zoom.
- **New:** Spots tab gains Following, Everyone, and Activity. Swipe between the three, and a new Profile tab shows your own spots in a grid.
- **New:** Every sheet shares one look. Posts, stories, Wikipedia, plaques, places, venues, Resident Advisor, and cultural events now all open in the same consistent dossier-style sheet.
- **Fix:** Spot photos attach the moment you add them, the location field now selects all its text on tap, and story cards match the app's square-corner style.
- **Internal:** Two build fixes: missing files added to the Xcode target, a missing import restored.

## Oct 10, 2026

- **New:** Spot composer and headers polished. The spot composer's location field is now always visible, Passport header chips are a consistent size, and screen headers fade out instead of ending in a hard line.
- **New:** Story card tucks away neatly. It now sits higher on screen and collapses into a remembered STORY tab; years display without a comma, so "1925" instead of "1,925."
- **Internal:** Fixed a batch of bad AI-written story rewrites in the database.

## Oct 9, 2026

- **Fix:** Search results load faster and cleaner. Search no longer shows duplicate Apple results for addresses we already have, surfaces architect matches sooner, and paints results before the extra data finishes loading.
- **New:** Passport is a full screen again, with pushed pages and larger headers; Collected sets now hold a fixed order.
- **New:** People on lists get a real face. People in lists now show as archetype-colored cards with their orb avatar, and other users' profiles now use the same layout as your own Passport.
- **Fix:** AR pin labels hold steady and no longer jitter as you move the camera.
- **New:** Map and scan get their designed look. The map now shows a featured story card near you, our own results stay above Apple's, and scanning shows the designed candidate cards with a steadier targeting cone, plus a restored "Pick it on the map" fallback.
- **New:** Posting a spot now matches the intended design exactly.
- **Internal:** Build fixes, a fallback and logging for when there's no nearby story to show, the start of a backend table rename, and a tightened archetype-sync check.

## Oct 7, 2026

- **New:** Collected gains sets and counts. Collected buildings now group into sets with collector counts and a headline that calls out anomalies.
- **New:** Kit has one consistent voice. Kit now speaks as one voice across stories, places, chat, and building hooks, stories now carry real people's accounts, and the Atlas Obscura attribution mark was dropped.
- **New:** First run adds a Spots beat, introducing Spots as part of the opening walkthrough.
- **New:** Search for Kit moved under Collect, and swiping down now closes story, Passport, and profile sheets.
- **New:** Tap a Collected set to see its stickers.
- **Fix:** Story pins cleaned up. Category icons are back on story pins (smaller), and the Wikipedia sheet no longer shows a redundant badge.
- **New:** Adding a spot's photo is simpler, now using the system photo picker instead of a blank first sheet.
- **New:** Lists split into two clear sections, each explaining how things get added.
- **New:** Venue search is back, done Kit's way.
- **Internal:** Two build fixes and a database change that keeps your primary archetype in sync with your orb.

## Oct 6, 2026

- **New:** Redesign v1 ships. The first wave of a full visual and structural redesign landed today, covering the Passport, Map, and Building pages described below.
- **New:** Map controls simplified. The map's 10-toggle layers panel collapsed into 4 chip groups, plus a Saved chip, a "Walk these" chip, and quick settings, replacing the old LAYERS button.
- **New:** Spots: a new way to post. Post a "spot" with a tag and a choice of who sees it, tap any spot to open it on the map, and public spots stay blurred until you're within 200 meters.
- **New:** Collected: your buildings become stickers. Scanning or collecting a building now earns a cutout sticker, shown on your Passport grouped by borough, with rarity based on how unusual or old the building is.
- **New:** Passport reorganized around your Collected stickers, a streak-and-follows header line, and consistent section labels, dropping the old featured-building and achievement blocks.
- **New:** Building pages redesigned to lead with the story instead of architecture facts, using the Field Dossier visual style throughout, with nearby spots shown and community edits framed as "Fix or add info."
- **New:** One place to keep things: Lists. "Want to see" and saved routes moved into Lists; routes now open on demand from a map chip instead of living in Saved.
- **Fix:** Kit speaks less, more usefully. Kit's orb no longer pops up unprompted, only speaks when it's actually answering something, and focuses on "Ask Kit" instead of opening routes.
- **New:** XP works quietly in the background. XP no longer shows in the UI, and every XP-gated action is now free to use.
- **New:** Orb detail explains itself. Tapping into your orb's detail view now explains what its color means.
- **New:** Hard corners, app-wide. The redesign's square-cornered look was applied everywhere it touched, replacing the old rounded style.
- **New:** Scan shows candidate cards for the buildings in front of you instead of a single guess.
- **New:** A real first run. Onboarding was reworked to show what the app does instead of explaining it in text.
- **Internal:** Cleanup and telemetry. Removed unreferenced files and dead map code, fixed a build issue in profile views, and added telemetry for scan labels that appear and then vanish.

## Oct 3, 2026

- **Fix:** AR scan pins fixed for every building. Pins over buildings in AR no longer drift in a figure-8 pattern.

## Oct 1, 2026

- **Fix:** Search falls back gracefully. If the main search backend returns nothing, search now falls back to a plain text search instead of showing no results.
- **Internal:** Added diagnostic logging to search, to help track down issues faster.

## Sep 29, 2026

- **Fix:** Scan pins survive steel-frame buildings. Fixed scan pins disappearing near steel-frame buildings, and scans you finish by picking from the map now keep their photo.
- **New:** Square, filled-in route photos. Route summary photos are now square, using the venue's photo or a Look Around image when one isn't available.
- **New:** Stop photos on your route summary. Your walk's route summary now shows a photo for each stop along the way.
- **Fix:** Walks use less battery. Tracking a walk now updates the Live Activity, route, and your location less aggressively, so it drains less battery.
- **Fix:** Less battery drain when idle. The app now uses less battery while sitting idle, from the orb animation, map pins, search bar, error reporting, and AR scanning.
- **Fix:** Plaque details restored. Fixed plaque details disappearing, a side effect of a recent update that added place details.
- **Fix:** Search shows nearby results first. Browsing search now leads with results near you, and Apple Maps or events no longer hold up the rest of the results.
- **Fix:** Search feels faster. Search now starts preparing your query in the background while you're still typing.

## Sep 28, 2026

- **Internal:** Where search re-indexing lives, documented. Internal documentation change; nothing visible in the app.
- **New:** Places from search can be saved. Parks, cemeteries, and landmarks found through search can now be opened, pinned, and saved like any other place.
- **Fix:** Steadier, clearer map pins. Map pins now stay a consistent size with bigger, clearer text and icons.
- **New:** One add-to-list sheet everywhere. Adding something to a list now uses one consistent sheet on every page, with a note about who can see your lists.
- **Fix:** Empty "on lists" section loads. Fixed the "on lists" section failing to load when a place wasn't on any list yet.
- **Fix:** Lists refresh immediately. Lists now update right after you publish, add, describe, or remove something, with a clearer remove button.
- **New:** Thumbnails on list cards. List cards now show a thumbnail image for venues, places, and lore entries.
- **Fix:** List details refresh after adding. The list detail screen now updates right away after you add something from search.
- **Fix:** List search works without location. Searching to add something to a list no longer requires your location or a search radius.
- **Fix:** Far-away places show up in list search. Removed a distance limit that was hiding far-away places from list search results.
- **Fix:** List search centers on you. List search now centers on your location, shows Apple Maps results sooner, and drops Wikipedia as a source.
- **Internal:** List search screen renamed. Internal rename to avoid a naming conflict between two similar screens; nothing visible changes.
- **Fix:** Likes crash fixed. Internal fix to prevent a crash in the app's Likes feature.
- **New:** Public lists show on their places. Building and place pages now show any public lists that include them.
- **Internal:** Lists read buildings and places directly. Internal change to how lists reference buildings and places; no visible change.
- **Internal:** Publish rules recorded. Internal database record-keeping; nothing visible in the app.
- **New:** Add anything to a list, with descriptors. You can now add anything searchable to a list, and buildings and places show short descriptors.
- **New:** Like anything in the app. You can now like anything in the app, shown in a compact strip of your likes.
- **Fix:** Like scaled back, then expanded. Like was briefly limited to buildings and lore only, then extended again below.
- **New:** Like covers plaques, wiki entries, and places. Like now works on plaques, wiki entries, and places too, and your Liked tab shows everything you've liked.
- **New:** Liked and Wishlist split cleanly. Your Liked tab now includes liked buildings, while things you want stay in your Wishlist.
- **Internal:** Database naming cleanup. Internal cleanup now that a database naming inconsistency is fixed; nothing visible changes.
- **New:** Events get their own look in Wishlist. Events in your Wishlist now get their own icon and color instead of sharing one with other types.
- **New:** Real sharing for your orb and Passport. Sharing your orb now shares a real image, your Passport has a share button, and liked items open inside the app instead of a browser.
- **Fix:** Sharing and comments fixed. Fixed the shared orb image, made liked items easier to tap, kept venues opening in-app, and fixed comments not opening.
- **Internal:** Database migration prepared. Prepared a database change that hasn't been turned on yet; no visible effect until it is.
- **Fix:** Profile page fixed. Fixed profile tabs not loading, incorrect scan counts, and who liked what; profiles now open as a full page.
- **Fix:** Cleaner building share cards. Removed a leftover block of facts that was showing up by mistake on shared building cards.
- **Fix:** Notifications crash fixed. Fixed a bug that could crash the notifications screen.
- **Fix:** Event posts keep loading. Fixed a data format bug that could stop post feeds from loading.
- **New:** See other people's Passports. You can now view other people's Passports, see a feed of who you follow, and get follow activity.
- **New:** Follow, block, and go private. Added following, blocking, and private accounts, plus a push notification when someone follows you.
- **Fix:** Orb is your one identity image. Simplified profiles to use just the orb as your identity image, and fixed a text-casing bug.
- **New:** Groundwork for follows and privacy. Laid the groundwork for follows and privacy, and gave sign-in, posts, and share cards a less generic feel.

## Sep 27, 2026

- **New:** Animated first-time tours. Your first tour of the app now plays out on the real map and your building card, instead of screens of text.
- **New:** Opens on a building, not a sign-in form. New users land on a real building right away instead of hitting a sign-in screen first.
- **Internal:** Cleaner beta usage counts. Internal reporting now excludes the team's own test accounts. Nothing visible changes for you.
- **Fix:** Map picker as a fallback for scanning. If the camera can't label buildings around you, you now get a map to pick from instead of a dead end.
- **Fix:** Steadier building photos and pins. Building photos stop flip-flopping between sources, and map pins now line up with the real building outline.
- **New:** Posts crop to a square. Posts are now cropped to a square, both when you upload and in the feed, for a consistent grid.
- **New:** Photos shown at full size (earlier attempt). An earlier pass showed photos uncropped at their real shape. Replaced later the same day by the square-crop version above.
- **Fix:** Building photo stops reshuffling. The featured photo on a building page now stays put instead of changing every time you reopen it.
- **Fix:** Scan saves retry automatically. A failed scan save now retries on its own, you won't earn XP for a scan that didn't save, and photo uploads keep going even if the scan itself fails.
- **Fix:** Search taps do both jobs. Tapping a search result now moves the map there and opens the details, instead of only one or the other.
- **Fix:** Like and Comment buttons revived. Fixed a bug where the next card's photo was covering a post's Like and Comment buttons.
- **Fix:** More reliable post buttons. Rebuilt how Like, Comment, and Directions respond to taps for steadier behavior.
- **Fix:** Edge-swipe-back fixed. The swipe-back gesture now only triggers from the screen edge, not accidentally mid-swipe.
- **Fix:** Map layers panel stays open. The layers panel no longer closes itself while you're scrolling through its options.
- **Fix:** Post buttons, another pass. Further fix to Like and Comment so they behave consistently with the rest of the app.
- **Fix:** Map panel drag reverted. Reverted the post panel to respond directly to your finger, undoing an experiment that made dragging feel off.
- **Fix:** Posts panel rebuilt from scratch. Rebuilt the map's posts panel on top of Apple's native sheet after earlier patches didn't hold.

## Sep 26, 2026

- **Fix:** Posts feed responsive again. Fixed the map's post feed not responding to taps, and a notification badge that could get stuck after clearing once.
- **Fix:** Posting fixed. Posting was completely broken. Fixed by removing a wrapper component that was causing it.
- **Fix:** Fix/Story search uses the real database. Searching for a building inside a Fix or Story submission now searches the actual building database.
- **Fix:** Posting fixed, again. Another round on broken posting, plus support for selecting multiple fields and correctly scoped badge counts.
- **Fix:** App icon badge actually clears. Clearing notifications in the app now also clears the number on your Home Screen icon, not just the in-app strip.
- **Fix:** Map posts panel matches Passport. The map's posts panel now looks and behaves like the vertical feed on your Passport.
- **New:** Attach photos to a Story or Fix. You can now add photos to a Story or Fix submission alongside your text.
- **Fix:** Contribute screen cleanup. Tightened the header, restored a missing Post option, merged Fix and Story into one flow, and fixed the photo picker collapsing unexpectedly.
- **New:** Public toggle on every list. Any list you make can now be marked public, with a tag showing which ones are on your overview.
- **New:** Notifications redesigned. Notification cards got a new look, read status now reflects reality, and there are new glow and swipe animations.
- **New:** Bars and restaurants on lists. You can now add bars and restaurants to lists, with public toggles and short descriptions.
- **New:** Verified scans. Scans submitted through Contribute are now checked against the main database before counting as verified.
- **New:** Submissions validated server-side. Contribute submissions are now checked, rate-limited, and rewarded with XP on the server, not just on your phone.
- **New:** One shared flow for contributing. Every way to contribute, scanning, posting, filing a fix or story, now goes through one flow instead of several separate ones.
- **New:** Posts linked to their building. Posts now carry a direct reference to the specific building they're about.
- **Fix:** Post permission check fixed. Fixed a bug where submitting a post incorrectly checked your XP total for permission.
- **Internal:** AR button relabeled. The AR camera button now reads "MAKE A POST," and background maintenance now logs its own progress.
- **New:** Archive buildings feed the map's density. Older, archived buildings now count toward the map's density view, and your Kit-picks preference is remembered.
- **Fix:** Wishlist folder fixed. Fixed the built-in Wishlist folder on the Lists page.
- **Fix:** Style matching reads full phrases. Fixed the style engine dropping words, which had caused a style like "Modern Renaissance" to be read as just "modernist."
- **New:** Venue pages show their description. Venue pages now display their write-up instead of leaving it out.
- **Fix:** Search results stay local. Results pulled from Apple Maps are now kept relevant to where you are, instead of surfacing distant matches.

## Sep 25, 2026

- **New:** Heatmap gap fixed, Kit picks toggle added. Fixed a gap in the map's post heatmap and added a toggle for Kit's picks.
- **Fix:** One bad reference no longer breaks every lore page. Fixed an error where a single bad reference was breaking the history text on every building.
- **Fix:** Push notifications reach your device again. Fixed analytics tracking accidentally swallowing the token your phone needs to receive push notifications.
- **Internal:** Push setup now logs each step. Added internal logging to notification setup, so issues are easier to track down.
- **New:** Turn on push notifications from Settings. You can now turn on push notifications directly from Settings, without leaving the app.
- **New:** Directions from posts and buildings. Added a Directions button to post cards, the post sheet, and building pages so you can navigate there directly.
- **Fix:** Map labels stop wrapping on smaller phones. Fixed map control labels wrapping awkwardly on smaller iPhone screens.
- **New:** Quiz progress is saved. If you close the app mid-quiz, your progress is saved and you can pick up where you left off.
- **New:** Quiz results point to your Passport. The quiz results screen now tells you where your orb ends up: your Passport.
- **Fix:** Passport tab always visible. The Passport tab is always shown now. Guests just get prompted to sign in when they tap it, instead of the tab disappearing.
