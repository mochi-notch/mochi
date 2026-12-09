import Foundation

enum IslandBackground: String, CaseIterable, Identifiable {
    case automatic
    case forest
    case grassland
    case water
    case ground
    case desert
    case village
    case void
    case mushroomGrotto
    case winter

    static let terrains: [IslandBackground] = [.forest, .grassland, .water, .ground, .desert, .village, .void, .mushroomGrotto, .winter]

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: String(localized: "Auto")
        case .forest: String(localized: "Forest")
        case .grassland: String(localized: "Grassland")
        case .water: String(localized: "Water")
        case .ground: String(localized: "Ground")
        case .desert: String(localized: "Desert")
        case .village: String(localized: "Village")
        case .void: String(localized: "Void")
        case .mushroomGrotto: String(localized: "Mushroom Grotto")
        case .winter: String(localized: "Winter")
        }
    }

    var assetName: String {
        switch self {
        case .forest: "ForestIsland"
        case .automatic, .grassland: "GrassIsland"
        case .water: WaterAnimation.assetName(frame: 0)
        case .ground: "IslandGround"
        case .desert: "DesertIsland"
        case .village: "VillageIsland"
        case .void: "VoidIsland"
        case .mushroomGrotto: "MushroomGrottoIsland"
        case .winter: "WinterIsland"
        }
    }

    var isPanorama: Bool {
        switch self {
        case .forest, .desert, .village, .void, .mushroomGrotto, .winter: true
        case .automatic, .grassland, .water, .ground: false
        }
    }

    static func resolve(_ rawValue: String?) -> IslandBackground {
        rawValue.flatMap(Self.init(rawValue:)) ?? .forest
    }
}

enum WaterAnimation {
    static let frameCount = 8
    static let framesPerSecond: Double = 4

    static func frameIndex(at date: Date, reduceMotion: Bool = false) -> Int {
        guard !reduceMotion else { return 0 }
        let frame = Int(floor(date.timeIntervalSinceReferenceDate * framesPerSecond))
        return ((frame % frameCount) + frameCount) % frameCount
    }

    static func assetName(frame: Int) -> String {
        "IslandWater\(frame)"
    }
}
