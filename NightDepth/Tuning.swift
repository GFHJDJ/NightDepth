import Foundation

/// How the picture is drawn. Every value runs from 0 to 1, and 0.5 is the standard look.
struct Tuning: Equatable {
    var smoothness: Float = 0.5
    var shadows: Float = 0.5
    var outlines: Float = 0.5
    var brightness: Float = 0.5
    var color: Float = 0.5

    struct Dial: Identifiable {
        let title: String
        let key: String
        let path: WritableKeyPath<Tuning, Float>
        var id: String { key }
    }

    static var dials: [Dial] {
        [
            Dial(title: "Smoothness", key: "tuneSmoothness", path: \.smoothness),
            Dial(title: "Shadows", key: "tuneShadows", path: \.shadows),
            Dial(title: "Outlines", key: "tuneOutlines", path: \.outlines),
            Dial(title: "Brightness", key: "tuneBrightness", path: \.brightness),
            Dial(title: "Color", key: "tuneColor", path: \.color)
        ]
    }

    static func load(from defaults: UserDefaults) -> Tuning {
        var tuning = Tuning()
        for dial in dials where defaults.object(forKey: dial.key) != nil {
            tuning[keyPath: dial.path] = min(max(defaults.float(forKey: dial.key), 0), 1)
        }
        return tuning
    }

    func save(to defaults: UserDefaults) {
        for dial in Tuning.dials {
            defaults.set(self[keyPath: dial.path], forKey: dial.key)
        }
    }
}
