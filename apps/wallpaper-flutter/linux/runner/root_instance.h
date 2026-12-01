#ifndef RUNNER_ROOT_INSTANCE_H_
#define RUNNER_ROOT_INSTANCE_H_

#include <gio/gio.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>

#include <chrono>
#include <functional>
#include <cerrno>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

// Data-root ownership lives on the session bus and is released by process
// death. GtkApplication itself must remain NON_UNIQUE until Dart resolves root.
class RootInstance {
 public:
  enum class Claim { owner, forwarded, failed };
  using Accept = std::function<bool(std::vector<std::string>, bool)>;
  RootInstance() = default;
  RootInstance(const RootInstance&) = delete;
  RootInstance& operator=(const RootInstance&) = delete;
  void StopAccepting() { accept_ = {}; }
  static bool SameDirectory(const std::string& left, const std::string& right) {
    const auto identity = PhysicalIdentity(left, true);
    return !identity.empty() && identity == PhysicalIdentity(right, true);
  }
  static bool SameFile(const std::string& left, const std::string& right) {
    const auto identity = PhysicalIdentity(left, false);
    return !identity.empty() && identity == PhysicalIdentity(right, false);
  }
  ~RootInstance() {
    ReleaseName();
    if (lock_fd_ >= 0) close(lock_fd_);
    if (registration_) g_dbus_connection_unregister_object(connection_, registration_);
    g_clear_object(&connection_);
  }

  Claim Acquire(const std::string& root, const std::vector<std::string>& arguments,
                bool background, Accept accept, std::string* error) {
    const auto identity = PhysicalIdentity(root, true);
    if (identity.empty()) {
      *error = "Could not identify the data directory."; return Claim::failed;
    }
    if (owner_) {
      if (identity_ == identity) return Claim::owner;
      *error = "This process already owns another data directory."; return Claim::failed;
    }
    if (registration_) { g_dbus_connection_unregister_object(connection_, registration_); registration_ = 0; }
    g_clear_object(&connection_);
    g_autoptr(GError) failure = nullptr;
    connection_ = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &failure);
    if (!connection_) { *error = failure->message; return Claim::failed; }
    accept_ = std::move(accept);
    static const char xml[] =
        "<node><interface name='com.still.app.RootInstance'>"
        "<method name='Forward'><arg type='b' direction='in'/>"
        "<arg type='as' direction='in'/><arg type='b' direction='out'/>"
        "</method></interface></node>";
    g_autoptr(GDBusNodeInfo) node = g_dbus_node_info_new_for_xml(xml, nullptr);
    static const GDBusInterfaceVTable vtable = {HandleCall, nullptr, nullptr, {nullptr}};
    registration_ = g_dbus_connection_register_object(connection_, kPath,
        node->interfaces[0], &vtable, this, nullptr, &failure);
    if (!registration_) { *error = failure->message; return Claim::failed; }
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
    std::string last_error;
    while (true) {
      g_autoptr(GError) attempt_error = nullptr;
      g_autoptr(GVariant) response = g_dbus_connection_call_sync(connection_,
          "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
          "RequestName", g_variant_new("(su)", identity.c_str(), 4u), G_VARIANT_TYPE("(u)"),
          G_DBUS_CALL_FLAGS_NONE, 10000, nullptr, &attempt_error);
      if (!response) {
        *error = attempt_error ? attempt_error->message : "DBus RequestName failed.";
        return Claim::failed;
      }
      guint status = 0; g_variant_get(response, "(u)", &status);
      if (status == 1) {
        identity_ = identity; name_owned_ = true;
        if (!AcquireRootLock(root, error)) { ReleaseName(); return Claim::failed; }
        owner_ = true;
        return Claim::owner;
      }
      if (status != 3) {
        *error = "Could not establish the data directory instance owner.";
        return Claim::failed;
      }
      GVariantBuilder values; g_variant_builder_init(&values, G_VARIANT_TYPE("as"));
      for (const auto& argument : arguments) g_variant_builder_add(&values, "s", argument.c_str());
      g_autoptr(GVariant) acknowledged = g_dbus_connection_call_sync(connection_,
          identity.c_str(), kPath, "com.still.app.RootInstance", "Forward",
          g_variant_new("(bas)", background, &values), G_VARIANT_TYPE("(b)"),
          G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, &attempt_error);
      gboolean accepted = FALSE;
      if (acknowledged) g_variant_get(acknowledged, "(b)", &accepted);
      if (accepted) return Claim::forwarded;
      last_error = attempt_error
          ? attempt_error->message
          : "The existing instance did not accept this launch. Retry when it is ready.";
      if (std::chrono::steady_clock::now() >= deadline) {
        *error = last_error;
        return Claim::failed;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(25));
    }
  }

 private:
  void ReleaseName() {
    if (!connection_ || !name_owned_) return;
    g_autoptr(GVariant) ignored = g_dbus_connection_call_sync(connection_,
        "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
        "ReleaseName", g_variant_new("(s)", identity_.c_str()), nullptr,
        G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, nullptr);
    (void)ignored;
    name_owned_ = false;
  }
  bool AcquireRootLock(const std::string& root, std::string* error) {
    const int directory = open(root.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (directory < 0) { *error = "Could not open the data directory for instance locking."; return false; }
    const int file = openat(directory, ".still-instance.lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    close(directory);
    if (file < 0) { *error = std::string("Could not open .still-instance.lock safely: ") + strerror(errno) + " (links are not allowed)."; return false; }
    struct stat info{};
    if (fstat(file, &info) || !S_ISREG(info.st_mode) || info.st_nlink != 1 ||
        info.st_uid != geteuid() || fchmod(file, 0600)) {
      close(file); *error = "The instance lock must be a private regular file owned by the current user."; return false;
    }
    if (flock(file, LOCK_EX | LOCK_NB)) {
      const auto failure = errno;
      close(file);
      *error = failure == EWOULDBLOCK || failure == EAGAIN
          ? "The data directory is busy in another session. Close that Still instance before opening it here; windows cannot be activated across sessions."
          : std::string("The filesystem could not lock the data directory: ") + strerror(failure);
      return false;
    }
    lock_fd_ = file;
    return true;
  }
  static std::string PhysicalIdentity(const std::string& path, bool directory_required) {
    struct stat info{};
    if (path.empty() || path[0] != '/' || stat(path.c_str(), &info) ||
        (directory_required ? !S_ISDIR(info.st_mode) : !S_ISREG(info.st_mode))) return {};
    return "com.still.app.root.d" + std::to_string(info.st_dev) + ".i" + std::to_string(info.st_ino);
  }
  static constexpr const char* kPath = "/com/still/app/RootInstance";
  static void HandleCall(GDBusConnection*, const gchar*, const gchar*, const gchar*,
                        const gchar* method, GVariant* parameters,
                        GDBusMethodInvocation* invocation, gpointer data) {
    auto* self = static_cast<RootInstance*>(data);
    if (!self->owner_ || g_strcmp0(method, "Forward")) {
      g_dbus_method_invocation_return_error_literal(invocation, G_IO_ERROR,
          G_IO_ERROR_NOT_SUPPORTED, "This process does not own the requested data directory."); return;
    }
    gboolean background = FALSE;
    g_auto(GStrv) values = nullptr;
    g_variant_get(parameters, "(b^as)", &background, &values);
    std::vector<std::string> arguments;
    size_t bytes = 0;
    for (gchar** value = values; *value; ++value) {
      bytes += strlen(*value);
      if (arguments.size() >= 256 || bytes > 65536) {
        g_dbus_method_invocation_return_value(invocation, g_variant_new("(b)", FALSE)); return;
      }
      arguments.emplace_back(*value);
    }
    const bool accepted = self->accept_ && self->accept_(std::move(arguments), background);
    g_dbus_method_invocation_return_value(invocation, g_variant_new("(b)", accepted));
  }
  GDBusConnection* connection_ = nullptr;
  guint registration_ = 0;
  bool owner_ = false;
  bool name_owned_ = false;
  int lock_fd_ = -1;
  std::string identity_;
  Accept accept_;
};
#endif
