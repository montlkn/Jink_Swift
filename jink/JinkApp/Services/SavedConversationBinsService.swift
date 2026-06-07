import Foundation
import Supabase
import PostgREST

/// Phase 4.2 — returns the set of BINs the current user has saved a
/// conversation about. Drives the map dog-ear overlay: any pin whose BIN is
/// in this set renders a small folded-corner glyph. Empty set on auth or
/// network failure (dog-ears just don't render).
enum SavedConversationBinsService {
    static func fetch(userId: String) async -> Set<String> {
        struct Row: Decodable { let bin: String? }
        do {
            let rows: [Row] = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("bin")
                .eq("user_id", value: userId)
                .eq("context_type", value: "building")
                .not("bin", operator: .is, value: "null")
                .execute()
                .value
            return Set(rows.compactMap { $0.bin?.replacingOccurrences(of: ".0", with: "") })
        } catch {
            return []
        }
    }

    /// Fetches minimal Building objects (bin + coords + name + address) for the
    /// given BIN set, querying the buildings DB. Used by the map to render
    /// dog-ear pins for saved conversations whose building lies outside the
    /// current 2km nearby_buildings viewport fetch. Empty result on any error.
    static func fetchBuildings(forBins bins: Set<String>) async -> [Building] {
        guard !bins.isEmpty else { return [] }
        struct Row: Decodable {
            let bin: FlexBin?
            let building_name: String?
            let address: String?
            let geocoded_lat: FlexDouble?
            let geocoded_lng: FlexDouble?
        }
        // The buildings DB stores `bin` as a string with a ".0" suffix
        // ("1015862.0"), not as a clean integer. Send both forms so the
        // IN-clause hits whichever the column actually contains.
        var binList: [String] = []
        for raw in bins {
            let clean = raw.replacingOccurrences(of: ".0", with: "")
            binList.append(clean)
            binList.append("\(clean).0")
        }
        do {
            let rows: [Row] = try await SupabaseService.shared.buildingsClient
                .from("buildings_full_merge_scanning")
                .select("bin,building_name,address,geocoded_lat,geocoded_lng")
                .in("bin", values: binList)
                .execute().value
            print("[SavedConvoBins] fetchBuildings: requested \(binList.count) bins, got \(rows.count) rows")
            return rows.compactMap { r -> Building? in
                guard let bin = r.bin?.stringValue, !bin.isEmpty,
                      let lat = r.geocoded_lat?.value,
                      let lng = r.geocoded_lng?.value else { return nil }
                return Building(
                    bin: bin,
                    bbl: nil,
                    name: r.building_name,
                    address: r.address,
                    architect: nil,
                    yearBuilt: nil,
                    style: nil,
                    description: nil,
                    aestheticProfile: nil,
                    latitude: lat,
                    longitude: lng,
                    materials: nil,
                    use: nil,
                    landmark: nil,
                    historicDistrict: nil,
                    borough: nil,
                    primaryAesthetic: nil,
                    secondaryAesthetic: nil,
                    heroImageUrl: nil
                )
            }
        } catch {
            print("[SavedConvoBins] fetchBuildings failed: \(error)")
            return []
        }
    }

    /// Most-recent saved conversation about `bin` for the current user.
    /// Used when a user taps the conversation bubble on a map pin — opens the
    /// stored chat in a sheet. Returns nil if none found or on error.
    static func fetchMostRecent(forBin bin: String, userId: String) async -> SavedConversation? {
        let clean = bin.replacingOccurrences(of: ".0", with: "")
        do {
            let rows: [SavedConversation] = try await SupabaseService.shared.client
                .from("saved_conversations")
                .select("*")
                .eq("user_id", value: userId)
                .eq("context_type", value: "building")
                .or("bin.eq.\(clean),bin.eq.\(clean).0")
                .order("created_at", ascending: false)
                .limit(1)
                .execute().value
            return rows.first
        } catch {
            print("[SavedConvoBins] fetchMostRecent failed: \(error)")
            return nil
        }
    }

    private struct FlexBin: Decodable {
        let stringValue: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let i = try? c.decode(Int.self) { stringValue = String(i) }
            else if let d = try? c.decode(Double.self) { stringValue = String(Int(d)) }
            else if let s = try? c.decode(String.self) {
                stringValue = s.replacingOccurrences(of: ".0", with: "")
            } else { stringValue = nil }
        }
    }

    private struct FlexDouble: Decodable {
        let value: Double?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) { value = d }
            else if let s = try? c.decode(String.self) { value = Double(s) }
            else { value = nil }
        }
    }
}
