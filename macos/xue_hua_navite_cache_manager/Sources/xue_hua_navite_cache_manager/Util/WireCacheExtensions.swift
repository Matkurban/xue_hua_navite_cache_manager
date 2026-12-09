import Foundation

internal extension WireCacheChecksumAlgorithm {
  var wireString: String {
    switch self {
    case .none: return "none"
    case .md5: return "md5"
    case .sha256: return "sha256"
    }
  }

  static func fromString(_ raw: String) -> WireCacheChecksumAlgorithm {
    switch raw.lowercased() {
    case "md5": return .md5
    case "sha256": return .sha256
    default: return .none
    }
  }
}

internal extension WireCacheEvictionPolicy {
  var wireString: String {
    switch self {
    case .lru: return "lru"
    case .lfu: return "lfu"
    case .fifo: return "fifo"
    case .ttlOnly: return "ttlOnly"
    }
  }
}
