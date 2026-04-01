# Jink V2 (Aura Profile Update)

A native iOS application designed to help users explore architectural landmarks through guided walks, building identification, and personalized aesthetic experiences. This version integrates the **Aura Profile** system and expanded personalization features, rebuilt completely in Swift.

---

## 🌆 Overview

**Jink** merges urban exploration with architectural intelligence. The app enables users to discover buildings, learn architectural history, and build a visual "aesthetic profile" that evolves as they explore. With the **Aura Profile**, users now receive dynamic recommendations based on their design sensibilities and past interactions.

---

## 🚀 Features

### 🏠 **Home Screen**

* Orb animation shown 
* Quick-start button for new Jink (architectural walk)
* Daily / Weekly Quest 
* Featured landmarks with cultural notes and 3D visual previews

### 🧭 **Jink (Walk Experience)**

* Customizable walk duration (5–120 minutes)
* Paid or free walks
* **Personalized Dérive** – guided by the user's **Aura Profile** aesthetic data
* Optional audio guidance with architectural commentary (much later to come)
* Can share lists as derives -- kind of like listening to someone elses playlist, user can choose a persoanlised walk or a "playlist walk"
* Progress visualization
* After walk summaries

### 📷 **Scan & Identify**

* Real-time building recognition powered by native iOS camera frameworks and Supabase ML endpoints
* Historical and stylistic metadata returned instantly
* User contributions enhance community database
* Offline caching of common landmarks for low-data scenarios
* Filters personalised information for you based on the building and your profile (exa.ai integration)

### 🌈 **Aura Profile (New)**

* **Aesthetic fingerprint** generated from user interactions (styles, walks, scans)
* Dynamic personality visualization through color gradients and motion graphics
* Integration with walk recommendations and search suggestions
* Syncs seamlessly with user account via Supabase Auth

### 👤 **Passport**

* Full user profile and exploration history through a past walk section-- this is the map with fog of war view
* Custom achievements and walk badges
* Style evolution graph (tracks how user taste changes over time)
* Shareable journey summaries with photos and data overlays (Pro Users Only)

### 🔍 **Search**

* Location, period, and architectural style filters
* Supports fuzzy queries and aesthetic categories (e.g. *Brutalist calm*, *Organic flow*)
* Context-aware search: learns from recent activity
* Results shown on map near you

---

## 🧠 Architecture & Tech Stack

* **Swift & SwiftUI** – core mobile framework and UI components
* **Supabase** – backend database, authentication, and ML integration
* **Vision & CoreML** – high-performance image recognition
* **MapKit** – native mapping and location services
* **Feature-Based Architecture** – UI screens call `JinkApp/Features/**` modules; services and models are kept isolated for clean abstraction.

---

## 📁 Project Structure

```
Jink_Swift/
├── jink/
│   ├── jink.xcodeproj/         # Xcode project configuration
│   ├── JinkApp/                # Main iOS Application Target
│   │   ├── App/                # App entry point and global state
│   │   ├── Data/               # Data models and structures
│   │   ├── DesignSystem/       # Shared UI components and styling
│   │   ├── Features/           # Core feature modules (Auth, Explore, Passport, etc.)
│   │   ├── Navigation/         # App routing and deep linking
│   │   └── Services/           # API integrations and background tasks
│   └── JinkWidget/             # iOS Home Screen / Lock Screen Widgets
├── docs/                       # Project documentation, plans, and migrations
├── supabase/                   # Supabase backend schema, migrations, and Edge Functions
└── README.md                   # You are here
```

---

## ⚙️ Installation & Setup

### Prerequisites

* Xcode 15+ (macOS)
* CocoaPods / Swift Package Manager
* Supabase project credentials

### Steps

```bash
git clone <repository_url>
cd Jink_Swift/jink
```

Open the Xcode project:

```bash
open jink.xcodeproj
```

Configure environment variables:
Create a `.env` or `Secrets.xcconfig` file as required by the Xcode configuration, providing your Supabase URL and Anon Key.

Run the app by selecting the `JinkApp` target and an iOS Simulator (iOS 17+) in Xcode.

Backend summary service deployment and other configuration guides are available in the `docs/` directory.

---

## 🧩 Key Components

### `ArchetypeOrb` / `AuraProfileCard`

Visual representation of the user's aesthetic identity using native SwiftUI. Animated gradient background reflects style preferences and exploration diversity.

### `WalkTypeSelector`

Compact control for selecting between Random and Personalized Dérive modes.

### `ScanOverlay`

Native AR overlay displaying building data, style labels, and historical snippets in real time.

---

## 🧭 Design Principles

* **Modularity** – components and services are decoupled
* **Performance** – caching, lazy-loading, and optimized native ML requests
* **Accessibility** – large touch areas, dark/light mode support natively via SwiftUI
* **Immersion** – native blur effects, motion-based transitions, and subtle haptics

---

## 📜 License

Licensed under the MIT License. See the [LICENSE](LICENSE) file for details.

---

### 🏛️ Built with purpose — for those who see cities as living museums.