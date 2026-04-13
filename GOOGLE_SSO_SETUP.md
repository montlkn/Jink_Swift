# Google SSO Setup Guide for Jink

To enable Native Google Sign-In, you need to configure both the Google Cloud Console and the Supabase Dashboard.

## 1. Google Cloud Console Configuration

1.  Go to the [Google Cloud Console](https://console.cloud.google.com/).
2.  Create a new project or select an existing one.
3.  Navigate to **APIs & Services > OAuth consent screen**.
    *   Choose **External** user type.
    *   Fill in the required app information.
    *   Add the `.../auth/v1/callback` URL from your Supabase project to the authorized domains if needed.
4.  Navigate to **APIs & Services > Credentials**.
5.  Click **Create Credentials > OAuth client ID**.
6.  Select **iOS** as the application type.
7.  Enter your **Bundle ID** (e.g., `com.yourdomain.jink`).
8.  Copy the **Client ID** and **iOS URL scheme** (the reversed client ID).

## 2. Xcode Configuration

1.  **Add Package:** Add the `GoogleSignIn` Swift Package: `https://github.com/google/GoogleSignIn-iOS`.
2.  **URL Scheme:** In your Xcode project settings:
    *   Select the **jink** target.
    *   Go to the **Info** tab.
    *   Expand **URL Types**.
    *   Add a new URL type and paste the **iOS URL scheme** (e.g., `com.googleusercontent.apps.123456789-abcdef...`) into the **URL Schemes** field.
3.  **Client ID:** The `GoogleSignIn` SDK will automatically look for the client ID in your `Info.plist` or you can configure it programmatically. For simplicity, add a key named `GIDClientID` to your `Info.plist` with the **Client ID** as the value.

## 3. Supabase Dashboard Configuration

1.  Go to your [Supabase Project Dashboard](https://app.supabase.com/).
2.  Navigate to **Authentication > Providers**.
3.  Enable the **Google** provider.
4.  Toggle **Skip nonce check** to `ON` (since we are using Native iOS SDK which handles its own nonces in a way that sometimes conflicts with Supabase's default web-based check).
5.  (Optional but recommended) Paste your Google **Client ID** into the **Authorized Client IDs** field to ensure only your app can authenticate.

## 4. Finalizing

Once these steps are complete, the "Sign in with Google" button in the app will launch the native iOS sign-in sheet, and the resulting ID token will be used to authenticate with Supabase.
