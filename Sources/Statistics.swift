import CSaysoCore
import Foundation

enum DictationStatistics {
    static func savedSeconds(words: Int, seconds: Double) -> Double {
        sayso_stats_saved_seconds(Int64(words), seconds)
    }
}
