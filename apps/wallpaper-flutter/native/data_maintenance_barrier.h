#ifndef STILL_DATA_MAINTENANCE_BARRIER_H_
#define STILL_DATA_MAINTENANCE_BARRIER_H_

#include <cstdint>
#include <functional>
#include <set>
#include <string>
#include <utility>
#include <vector>

// Main-platform-thread state shared by both desktop runners. An IPC receipt
// owns a ticket until Dart's externalCommand Future completes, including
// receipts accepted before applicationReady. Closing never discards tickets.
class DataMaintenanceBarrier {
 public:
  using Ticket = uint64_t;
  using Completion = std::function<void(bool, const std::string&)>;
  static constexpr size_t kMaximumOutstanding = 64;

  Ticket Accept() {
    if (closed_ || stopped_ || outstanding_.size() >= kMaximumOutstanding)
      return 0;
    const Ticket ticket = ++next_ticket_;
    outstanding_.insert(ticket);
    return ticket;
  }

  void Complete(Ticket ticket, bool success, const std::string& error = {}) {
    if (!outstanding_.erase(ticket)) return;
    if (!success && failure_.empty())
      failure_ = error.empty() ? "An accepted external command failed." : error;
    MaybeComplete();
  }

  void ApplicationReady() { ready_ = true; MaybeComplete(); }
  bool waiting() const { return static_cast<bool>(completion_); }
  bool closed() const { return closed_; }
  size_t outstanding() const { return outstanding_.size(); }

  void Close(Completion completion) {
    closed_ = true;
    if (completion_) {
      completion(false, "A data-maintenance barrier is already pending.");
      return;
    }
    if (stopped_) {
      completion(false, "The application is shutting down.");
      return;
    }
    completion_ = std::move(completion);
    MaybeComplete();
  }

  bool Open(std::string* error) {
    if (stopped_ || !ready_ || waiting() || !outstanding_.empty()) {
      *error = "Accepted external commands have not drained; the data gate remains closed.";
      return false;
    }
    failure_.clear();
    closed_ = false;
    return true;
  }

  void Timeout() {
    Finish(false, "Timed out waiting for application readiness and accepted external commands; the data gate remains closed.");
  }

  void Stop() {
    stopped_ = true;
    closed_ = true;
    Finish(false, "The application closed before accepted external commands drained.");
  }

 private:
  void MaybeComplete() {
    if (ready_ && outstanding_.empty() && completion_)
      Finish(failure_.empty(), failure_);
  }
  void Finish(bool success, const std::string& error) {
    const auto message = error;
    auto completion = std::move(completion_);
    completion_ = {};
    if (completion) completion(success, message);
  }
  bool ready_ = false;
  bool closed_ = false;
  bool stopped_ = false;
  Ticket next_ticket_ = 0;
  std::set<Ticket> outstanding_;
  std::string failure_;
  Completion completion_;
};

struct PendingExternalCommand {
  DataMaintenanceBarrier::Ticket ticket;
  std::vector<std::string> arguments;
};

#endif
