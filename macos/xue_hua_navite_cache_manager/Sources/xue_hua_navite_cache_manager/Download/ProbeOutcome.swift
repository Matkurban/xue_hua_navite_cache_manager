import Foundation

/// 零额外 RTT 首片探测结果枚举 / Outcome of the zero-extra-RTT first-chunk probe.
internal enum ProbeOutcome {
  case handedOffToChunked(PartialDownloadMeta, URL, Int32, Chunk0CompletionBridge)
  case fallbackSingleGET(dropExistingRecord: Bool)
  case finished
}
