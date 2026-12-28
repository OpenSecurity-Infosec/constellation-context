import Foundation

/// A number of tokens as a person reads it. It is an estimate, so it isn't
/// given to the last one.
enum TokenCount {
    static func shown(_ count: Int) -> String {
        let step = count < 100 ? 1 : count < 1_000 ? 10 : 100
        return ((count + step / 2) / step * step).formatted(.number.locale(Locale(identifier: "en_US")))
    }
}
