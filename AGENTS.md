# Repository Guidelines (Swift/iOS)

## Project Structure & Module Organization
- Native Swift source lives in `jink/JinkApp/` organized by feature: `App/`, `Services/`, `Features/`, `Models/`, `Navigation/`, `DesignSystem/`.
- Widgets: `jink/JinkWidget/`.
- Documentation: `docs/`.
- Supabase access: `jink/JinkApp/Services/SupabaseService.swift` and related feature-specific services.
- This is a 100% native SwiftUI application. No React Native or web views in main flows.

## Build, Test, and Development Commands
- Use **Xcode** (15+) to open `jink/jink.xcodeproj`.
- **Build & Run**: `Cmd + R` in Xcode.
- **Test**: `Cmd + U` in Xcode (XCTest).
- **Swift Package Manager**: Dependencies are managed via SPM in the Xcode project (Supabase, Mapbox, etc.).
- **Secrets**: Managed via `Secrets.xcconfig`. Copy `Secrets.xcconfig.example` to `Secrets.xcconfig` and populate.

## Coding Style & Naming Conventions
- Language: **Swift 6** / **SwiftUI**.
- Indentation: 4 spaces (standard Swift convention).
- Files: PascalCase (`BuildingInfoView.swift`), methods/variables: camelCase.
- Architecture: MVVM or similar (e.g., `ViewModel` + `@StateObject`/`@Observable`).
- Strictly native components: Use SwiftUI primitives, avoid UIKit unless necessary for specific complex views (e.g., Mapbox integration).
- Senior engineering patterns: Clean architecture, dependency injection where appropriate, and modular feature design.

## Testing Guidelines
- **XCTest**: Use XCTest for unit and UI tests.
- Mocking: Mock network/Supabase calls for deterministic unit tests.
- Manual checks: Open the app on an iOS 17+ simulator/device → verify the **Archetype Orb** (Metal/SwiftUI) reflects data from Supabase.

## Commit & Pull Request Guidelines
- Commits: Imperative, present tense, short scope-first subjects (e.g., `Fix: update BuildingInfoView layout for iPhone SE`).
- PRs must include: Purpose, screenshots (UI changes), validation steps, and any Supabase schema changes.

## Security & Configuration
- **Never commit secrets**. Keep API keys in `Secrets.xcconfig` (ignored by git).
- Supabase: Use the official `supabase-swift` library. Do not hardcode keys.
- Location/Camera: Ensure `Info.plist` contains appropriate usage descriptions.
