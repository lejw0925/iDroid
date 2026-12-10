// SPDX-License-Identifier: GPL-3.0-or-later

#include "../host/present_copies.hpp"

#include <cassert>
#include <future>

using namespace std::chrono_literals;

int main() {
  PresentCopies copies;
  copies.expect(129);
  assert(!copies.wait(129, 0ms));

  // Android can deliver an earlier draw after the next present has started waiting.
  copies.expect(130);
  auto next = std::async(std::launch::async, [&] { return copies.wait(130, 5s); });
  copies.complete(129);
  assert(next.wait_for(10ms) == std::future_status::timeout);
  copies.complete(130);
  assert(next.get());

  // A fast GPU draw can complete before its caller has started waiting.
  copies.expect(131);
  copies.complete(131);
  copies.complete(131);
  assert(copies.wait(131, 0ms));

  // Verify exact matching even when more than one caller has a present pending.
  copies.expect(132);
  copies.expect(133);
  copies.complete(133);
  assert(!copies.wait(132, 0ms));
  assert(copies.wait(133, 0ms));
}
