import Foundation

struct RedditPost: Identifiable, Decodable, Sendable {
    let id: String
    let title: String
    let body: String
    let score: Int
    let subreddit: String
    let url: URL
}
