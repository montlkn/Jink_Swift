# Jink

A native SwiftUI iOS app for exploring NYC architecture: point your camera at a building to identify it and get its history, discover buildings on a map, and build a passport of what you've found.

## Overview

Jink merges urban exploration with architectural intelligence. Three core loops:

- **Scan** — camera → building identification → architectural lore, powered by Vision/CoreML on-device plus a FastAPI backend (`ScanAPIService`) and Grok for narrative generation.
- **Explore (map)** — MapKit-based building discovery with archetype filters and community posts pinned to locations.
- **Passport** — profile hub: scanned buildings, stamps, liked places, and community contributions.

Guest mode lets people scan and explore before creating an account; an account is only required to keep a permanent passport.

## Architecture & Tech Stack

- **Swift & SwiftUI**, MVVM, `@Observable` (iOS 17+), pure async/await — no Combine, no UIKit except where a native control has no SwiftUI equivalent.
- **Supabase** — backend database, auth, split across two projects (buildings data vs. main app data; see CLAUDE.md).
- **MapKit** — the only map provider. No Mapbox, no Google Maps.
- **GPT Luna** — the only LLM, used for building lore/narrative generation via a Cloudflare Worker proxy.
- **Vision & CoreML** — on-device building recognition signal.

## Project Structure

```
Jink_Swift/
├── jink/
│   ├── jink.xcodeproj/         # Xcode project configuration
│   ├── JinkApp/                # Main iOS application target
│   │   ├── App/                # Entry point, AppState, ErrorHelpers
│   │   ├── Data/                # Static content
│   │   ├── DesignSystem/       # Custom UI components & theme
│   │   ├── Features/            # Views & ViewModels co-located, by feature
│   │   ├── Models/              # Data models
│   │   ├── Navigation/          # RootView (tab bar)
│   │   └── Services/            # Singleton services (Supabase, Location, Scan, Grok, ...)
│   ├── JinkWidget/              # Home Screen / Lock Screen widgets
│   ├── grok-proxy/              # Cloudflare Worker: Grok lore generation
│   ├── lore-proxy/              # Cloudflare Worker: lore support
│   └── nyc-archive-proxy/       # Cloudflare Worker: NYC archival photo lookup
├── docs/                        # Implementation notes, audits, and setup guides
├── supabase/                    # Supabase schema, migrations, and Edge Functions
└── CLAUDE.md                    # Build/run instructions and architecture rules
```

## Setup

See [CLAUDE.md](CLAUDE.md) for build/run commands and the list of required `Secrets.xcconfig` values.

## License

Licensed under the MIT License. See the [LICENSE](LICENSE) file for details.
