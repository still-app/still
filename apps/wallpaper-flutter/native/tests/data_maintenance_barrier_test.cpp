#include "../data_maintenance_barrier.h"

#include <cassert>
#include <iostream>

int main() {
  {
    DataMaintenanceBarrier barrier;
    const auto ticket = barrier.Accept();
    assert(ticket);
    int completions = 0;
    barrier.Close([&](bool success, const std::string&) {
      assert(success); ++completions;
    });
    assert(barrier.closed() && !barrier.Accept() && completions == 0);
    std::string error;
    assert(!barrier.Open(&error));
    barrier.ApplicationReady();
    assert(completions == 0);
    barrier.Complete(ticket, true);
    assert(completions == 1 && barrier.closed() && !barrier.Accept());
    assert(barrier.Open(&error));
    assert(barrier.Accept());
  }
  {
    DataMaintenanceBarrier barrier;
    barrier.ApplicationReady();
    const auto one = barrier.Accept();
    const auto two = barrier.Accept();
    int completions = 0;
    barrier.Close([&](bool success, const std::string& error) {
      assert(!success && error == "handler unavailable"); ++completions;
    });
    barrier.Complete(one, false, "handler unavailable");
    barrier.Complete(one, true);  // Duplicate replies never drain another import.
    assert(completions == 0 && barrier.outstanding() == 1);
    barrier.Complete(two, true);
    assert(completions == 1 && !barrier.Accept());
    std::string error;
    assert(barrier.Open(&error));
    barrier.Close([&](bool success, const std::string&) { assert(success); ++completions; });
    assert(completions == 2);
  }
  {
    DataMaintenanceBarrier barrier;
    std::vector<DataMaintenanceBarrier::Ticket> tickets;
    for (size_t i = 0; i < DataMaintenanceBarrier::kMaximumOutstanding; ++i)
      tickets.push_back(barrier.Accept());
    assert(!barrier.Accept());
    int completions = 0;
    barrier.Close([&](bool success, const std::string&) { assert(!success); ++completions; });
    barrier.Timeout();
    assert(completions == 1 && barrier.closed());
    std::string error;
    assert(!barrier.Open(&error));
    barrier.ApplicationReady();
    assert(!barrier.Open(&error));
    for (auto ticket : tickets) barrier.Complete(ticket, true);
    assert(completions == 1 && barrier.Open(&error));
  }
  {
    DataMaintenanceBarrier barrier;
    int completions = 0;
    barrier.Close([&](bool success, const std::string&) { assert(!success); ++completions; });
    barrier.Timeout();  // Even an empty startup queue must wait for readiness.
    assert(completions == 1);
    std::string error;
    assert(!barrier.Open(&error));
    barrier.ApplicationReady();
    assert(barrier.Open(&error));
    auto ticket = barrier.Accept();
    barrier.Close([&](bool success, const std::string&) { assert(!success); ++completions; });
    barrier.Stop();
    barrier.Complete(ticket, true);
    assert(completions == 2 && !barrier.Open(&error) && !barrier.Accept());
  }
  std::cout << "maintenance barrier state: startup, drain, failure, timeout, bounded receipts, explicit reopen and shutdown passed\n";
}
