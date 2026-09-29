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
