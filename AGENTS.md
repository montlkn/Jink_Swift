# Repository Guidelines (Swift/iOS)

## Project Structure & Module Organization
- Native Swift source lives in `jink/JinkApp/` organized by feature: `App/`, `Services/`, `Features/`, `Models/`, `Navigation/`, `DesignSystem/`, `Data/`.
- Widgets: `jink/JinkWidget/`.
- Documentation: `docs/`.
- Supabase access: `jink/JinkApp/Services/SupabaseService.swift` and related feature-specific services.
- Cloudflare Worker proxies (`jink/grok-proxy/`, `jink/lore-proxy/`, `jink/nyc-archive-proxy/`) back specific features server-side; they are separate Node projects, not part of the iOS target.
- This is a 100% native SwiftUI application. No React Native or web views in main flows.

## Build, Test, and Development Commands
- Use **Xcode** (15+) to open `jink/jink.xcodeproj`.
- **Build & Run**: `Cmd + R` in Xcode, or `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`.
- **Test**: no unit test target exists in this project.
- **Swift Package Manager**: Dependencies are managed via SPM in the Xcode project (Supabase, GoogleSignIn). No Mapbox — MapKit is the map provider.
- **Secrets**: Managed via `jink/JinkApp/Secrets.xcconfig` (uncommitted). See CLAUDE.md for the required keys.

## Coding Style & Naming Conventions
- Language: **Swift 6** / **SwiftUI**.
- Indentation: 4 spaces (standard Swift convention).
- Files: PascalCase (`BuildingInfoView.swift`), methods/variables: camelCase.
- Architecture: MVVM with `@Observable` (iOS 17+), pure async/await, no Combine/callbacks.
- Strictly native components: custom UI only, no default iOS/UIKit components except where a system control genuinely has no SwiftUI equivalent.
- Senior engineering patterns: Clean architecture, dependency injection where appropriate, and modular feature design.

## Commit & Pull Request Guidelines
- Commits: Imperative, present tense, short scope-first subjects (e.g., `fix(passport): update BuildingInfoView layout for iPhone SE`).
- PRs must include: Purpose, screenshots (UI changes), validation steps, and any Supabase schema changes.

## Security & Configuration
- **Never commit secrets**. Keep API keys in `Secrets.xcconfig` (ignored by git).
- Supabase: Use the official `supabase-swift` library. Do not hardcode keys. Anon keys only — never ship a `service_role` key client-side.
- Location/Camera: Ensure `Info.plist` contains appropriate usage descriptions.
