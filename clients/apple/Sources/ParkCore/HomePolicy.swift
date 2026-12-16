import Foundation

public enum HomePolicy {
    public enum State: Equatable { case initial, loading, ready, partial, cached, noMatch, unavailable, offline, failed, hidden }
    public static func order(_ saved:String) -> [String] {
        let known = "dhurlf"
        var seen=Set<Character>()
        let items = saved.filter { known.contains($0) && seen.insert($0).inserted }
        return (items.isEmpty ? known : items + known.filter { !seen.contains($0) }).map(String.init)
    }
    public static func visible(_ saved:String, hidden:String, personal:Bool) -> [String] {
        let result=order(saved).filter { !hidden.contains($0) && (personal || $0 == "d" || $0 == "f") }
        return !saved.contains("u") && result == ["u"] ? [] : result
    }
    public static func state(started: Bool, loaded: Bool, enabled: Int, matching: Int, failed: Bool, offline: Bool, hidden: Bool) -> State {
        if hidden { return .hidden }
        if !started { return .initial }
        if failed || offline {
            if matching > 0 { return offline ? .cached : .partial }
            return offline ? .offline : .failed
        }
        if !loaded { return .loading }
        if enabled == 0 { return .unavailable }
        return matching == 0 ? .noMatch : .ready
    }
}
