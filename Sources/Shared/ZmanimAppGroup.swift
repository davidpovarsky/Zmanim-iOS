import Foundation

enum ZmanimAppGroup {
    static let identifier = Bundle.main.object(forInfoDictionaryKey: "ZmanimAppGroup") as? String
        ?? "group.com.davidpovarsky.zmanim"
}
