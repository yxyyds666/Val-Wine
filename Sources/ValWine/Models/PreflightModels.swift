import Foundation
import SwiftUI

enum VersionCheckStepStatus: Equatable {
    case pending
    case running
    case passed
    case failed
}

struct VersionCheckStep: Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String
    var status: VersionCheckStepStatus
}

enum PreflightItemStatus: String, Codable, Equatable {
    case pass
    case warn
    case fail

    var accentColor: Color {
        switch self {
        case .pass: return Color(hex: 0x34D399)
        case .warn: return Color(hex: 0xFBBF24)
        case .fail: return Color(hex: 0xFF6B77)
        }
    }

    var systemImage: String {
        switch self {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }
}

struct PreflightCheckItem: Identifiable, Equatable {
    let id: String
    let group: String
    let title: String
    let status: PreflightItemStatus
    let detail: String
}

enum PreflightRunState: Equatable {
    case idle
    case running
    case repairing
    case completed(passed: Int, warned: Int, failed: Int, elapsedMs: Int)
    case error(String)

    var isBusy: Bool {
        switch self {
        case .running, .repairing:
            return true
        default:
            return false
        }
    }

    var isAllPassed: Bool {
        if case .completed(let passed, _, let failed, _) = self {
            return passed > 0 && failed == 0
        }
        return false
    }

    var hasFailure: Bool {
        switch self {
        case .completed(_, _, let failed, _):
            return failed > 0
        case .error:
            return true
        default:
            return false
        }
    }
}
