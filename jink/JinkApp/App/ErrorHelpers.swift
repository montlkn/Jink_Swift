import Foundation

extension Error {
    var userMessage: String {
        let raw = localizedDescription
        let lower = raw.lowercased()
        // Map common backend/network errors to readable messages
        if raw.contains("URLError") || raw.contains("network") || raw.contains("timed out") || raw.contains("offline") {
            return "Network error — check your connection and try again."
        }
        // Auth-specific copy (checked before the generic token branch, since a
        // bad-credentials message can also mention "token").
        if lower.contains("already registered") || lower.contains("already been registered") || lower.contains("user already exists") {
            return "That email is already registered — try signing in instead."
        }
        if lower.contains("invalid login") || lower.contains("invalid credentials") {
            return "Incorrect email or password."
        }
        if lower.contains("password") && (lower.contains("6 characters") || lower.contains("at least") || lower.contains("weak") || lower.contains("should be")) {
            return "Password must be at least 6 characters."
        }
        if lower.contains("email not confirmed") || lower.contains("not confirmed") {
            return "Please confirm your email first — check your inbox for the verification link."
        }
        if lower.contains("rate limit") || raw.contains("429") || lower.contains("too many") {
            return "Too many attempts — please wait a moment and try again."
        }
        if raw.contains("401") || raw.contains("JWT") || raw.contains("token") {
            return "Session expired — please sign in again."
        }
        if raw.contains("JSON") || raw.contains("decode") || raw.contains("unexpected") {
            return "Something went wrong. Please try again."
        }
        if raw.contains("409") || raw.contains("duplicate") || raw.contains("conflict") {
            return "This action was already completed."
        }
        // Default deny. Anything not matched above is backend text we did not
        // write — Postgres surfaces RLS failures as "new row violates row-level
        // security policy for table \"user_stamps\"", which is under 100 chars
        // and leaks the schema. Only strings we control reach the user.
        return "Something went wrong. Please try again."
    }
}
