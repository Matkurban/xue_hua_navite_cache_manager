#include "partial_checkpoint.h"

#include <algorithm>

namespace xue_hua_cache {

int64_t PartialCheckpoint::DownloadedBytes() const {
  int64_t sum = 0;
  for (const auto& c : chunks) {
    sum +=
        c.done ? c.ExpectedLength() : std::min(c.written, c.ExpectedLength());
  }
  return sum;
}

int64_t PartialCheckpoint::CompletedChunks() const {
  int64_t count = 0;
  for (const auto& c : chunks) {
    if (c.done) count++;
  }
  return count;
}

}  // namespace xue_hua_cache
