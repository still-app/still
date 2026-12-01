#ifndef STILL_LINUX_CUSTOM_COMMAND_H_
#define STILL_LINUX_CUSTOM_COMMAND_H_

#include <glib.h>
#include <algorithm>
#include <cerrno>
#include <chrono>
#include <filesystem>
#include <fcntl.h>
#include <optional>
#include <poll.h>
#include <set>
#include <signal.h>
#include <sys/stat.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include "../common/json_parser.h"

namespace custom_wallpaper {
struct Command {
  std::string executable;
  std::vector<std::string> arguments;
  int timeout_seconds = 10;
};
struct Configuration {
  Command command;
  bool per_display = false;
  std::vector<std::string> placements;
  std::optional<Command> query;
  std::string query_format = "path_map";
};
inline void keys(const Json& value, const std::set<std::string>& allowed) {
  for (const auto& entry : value.object())
    if (allowed.count(entry.first) == 0) throw std::runtime_error("Unknown command configuration field: " + entry.first);
}
inline const Json* field(const Json& value, const char* name) {
  const auto found = value.object().find(name);
  return found == value.object().end() ? nullptr : &found->second;
}
inline std::string replace(const std::string& input, const std::map<std::string, std::string>& values,
                           std::set<std::string>* used = nullptr) {
  std::string result;
  for (size_t i = 0; i < input.size();) {
    if (i + 1 < input.size() && input[i] == '{' && input[i + 1] == '{') {
      result += '{'; i += 2;
    } else if (i + 1 < input.size() && input[i] == '}' && input[i + 1] == '}') {
      result += '}'; i += 2;
    } else if (input[i] == '{') {
      const auto end = input.find('}', i + 1);
      if (end == std::string::npos) throw std::runtime_error("Unclosed command placeholder");
      const auto token = input.substr(i + 1, end - i - 1);
      const auto found = values.find(token);
      if (found == values.end()) throw std::runtime_error("Unknown command placeholder: " + token);
      if (used != nullptr) used->insert(token);
      result += found->second; i = end + 1;
    } else if (input[i] == '}') {
      throw std::runtime_error("Unexpected command brace; use }} for a literal brace");
    } else { result += input[i++]; }
  }
  return result;
}
inline Command parse_command(const Json& value, bool query) {
  keys(value, query ? std::set<std::string>{"executable", "arguments", "timeoutSeconds", "format"}
                    : std::set<std::string>{"executable", "arguments", "timeoutSeconds", "perDisplay", "placements"});
  Command command;
  command.executable = value.at("executable").string();
  if (command.executable.empty() || command.executable.size() > 4096 ||
      command.executable.find('\0') != std::string::npos ||
      command.executable.find_first_of("{}\r\n") != std::string::npos ||
      (command.executable.find('/') != std::string::npos && !g_path_is_absolute(command.executable.c_str())))
    throw std::runtime_error("Choose an absolute executable path or a program name on PATH");
  if (const auto* seconds = field(value, "timeoutSeconds")) {
    const auto timeout = seconds->integer();
    if (timeout < 1 || timeout > 10) throw std::runtime_error("Command timeout must be between 1 and 10 seconds");
    command.timeout_seconds = static_cast<int>(timeout);
  }
  bool image_placeholder = false;
  size_t bytes = 0;
  for (const auto& raw : value.at("arguments").array()) {
    const auto& argument = raw.string();
    bytes += argument.size();
    if (argument.find('\0') != std::string::npos || argument.size() > 16384 || bytes > 65536 || command.arguments.size() >= 64)
      throw std::runtime_error("Command arguments exceed the bounded argv limit");
    std::map<std::string, std::string> tokens;
    if (!query) tokens = {{"image", ""}, {"display", ""}, {"placement", ""}};
    std::set<std::string> used;
    replace(argument, tokens, &used);
    image_placeholder = image_placeholder || used.count("image") != 0;
    command.arguments.push_back(argument);
  }
  if (!query && !image_placeholder) throw std::runtime_error("Wallpaper command requires an {image} argument");
  return command;
}
inline std::optional<Configuration> load() {
  const char* override_path = g_getenv("STILL_PLATFORM_DRIVER_CONFIG");
  const char* data = g_getenv("STILL_PLATFORM_DRIVER_DATA");
  std::filesystem::path path;
  if (override_path != nullptr && *override_path != '\0') path = override_path;
  else if (data != nullptr && *data != '\0') path = std::filesystem::path(data) / "configuration.json";
  else return std::nullopt;
  if (!path.is_absolute()) throw std::runtime_error("Driver configuration path must be absolute");
  const int file = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
  if (file < 0) {
    if (errno == ENOENT && (override_path == nullptr || *override_path == '\0')) return std::nullopt;
    throw std::runtime_error("Cannot open the private driver configuration");
  }
  struct stat status{};
  if (fstat(file, &status) != 0 || !S_ISREG(status.st_mode) || status.st_uid != geteuid() ||
      (status.st_mode & 0777) != 0600 || status.st_size < 0 || status.st_size > 65536) {
    close(file); throw std::runtime_error("Driver configuration must be an owned, regular 0600 file smaller than 64 KiB");
  }
  std::string contents;
  char buffer[4096];
  ssize_t count;
  while ((count = read(file, buffer, sizeof(buffer))) > 0) {
    contents.append(buffer, static_cast<size_t>(count));
    if (contents.size() > 65536) { close(file); throw std::runtime_error("Driver configuration exceeds 64 KiB"); }
  }
  const int read_error = errno;
  close(file);
  if (count < 0) throw std::runtime_error("Cannot read driver configuration: " + std::string(g_strerror(read_error)));
  try {
    const auto document = JsonParser(contents).parse();
    keys(document, {"schemaVersion", "mode", "command", "query", "template"});
    if (document.at("schemaVersion").integer() != 1) throw std::runtime_error("Unsupported driver configuration version");
    const auto mode = document.at("mode").string();
    if (mode == "auto") return std::nullopt;
    if (mode != "command") throw std::runtime_error("Unknown driver configuration mode");
    Configuration result;
    const auto& raw = document.at("command");
    result.command = parse_command(raw, false);
    if (const auto* per_display = field(raw, "perDisplay")) result.per_display = per_display->boolean();
    std::set<std::string> used;
    for (const auto& argument : result.command.arguments)
      replace(argument, {{"image", ""}, {"display", ""}, {"placement", ""}}, &used);
    const bool display_placeholder = used.count("display") != 0;
    if (result.per_display && !display_placeholder) throw std::runtime_error("Per-display commands require {display}");
    result.placements = {"fill"};
    if (const auto* placements = field(raw, "placements")) {
      result.placements.clear();
      for (const auto& placement : placements->array()) {
        const auto& value = placement.string();
        if (value != "fill" && value != "fit" && value != "stretch" && value != "center" && value != "tile")
          throw std::runtime_error("Unsupported command placement");
        if (std::find(result.placements.begin(), result.placements.end(), value) != result.placements.end())
          throw std::runtime_error("Duplicate command placement");
        result.placements.push_back(value);
      }
      if (result.placements.empty()) throw std::runtime_error("Declare at least one command placement");
    }
    if (result.placements.size() > 1 && used.count("placement") == 0)
      throw std::runtime_error("Multiple placements require {placement}");
    if (const auto* query = field(document, "query"); query != nullptr && !query->is_null()) {
      result.query = parse_command(*query, true);
      if (const auto* format = field(*query, "format")) result.query_format = format->string();
      if (result.query_format != "path" && result.query_format != "path_map")
        throw std::runtime_error("Current wallpaper format must be path or path_map");
      if (result.per_display && result.query_format == "path")
        throw std::runtime_error("Per-display queries must return a path_map");
    }
    return result;
  } catch (const std::bad_variant_access&) {
    throw std::runtime_error("Invalid type in driver command configuration");
  } catch (const std::out_of_range&) {
    throw std::runtime_error("A required driver command configuration field is missing");
  }
}
inline bool executable_available(const Command& command) {
  g_autofree gchar* path = g_find_program_in_path(command.executable.c_str());
  return path != nullptr;
}
struct ChildSession {
  pid_t parent;
  sigset_t signal_mask;
};
inline void child_session(gpointer raw_session) {
  const auto* session = static_cast<const ChildSession*>(raw_session);
  if (prctl(PR_SET_PDEATHSIG, SIGKILL) < 0 || getppid() != session->parent) _exit(126);
  if (setsid() < 0) _exit(126);
  if (sigprocmask(SIG_SETMASK, &session->signal_mask, nullptr) < 0) _exit(126);
}
inline volatile sig_atomic_t active_process_group = 0;
inline void terminate_command(int signal) {
  if (active_process_group > 0) kill(-active_process_group, SIGKILL);
  _exit(128 + signal);
}
inline std::string run(const Command& command, const std::map<std::string, std::string>& tokens,
                      std::optional<std::chrono::steady_clock::time_point> operation_deadline = std::nullopt) {
  std::vector<std::string> values{command.executable};
  for (const auto& value : command.arguments) values.push_back(replace(value, tokens));
  std::vector<gchar*> argv;
  for (auto& value : values) argv.push_back(value.data());
  argv.push_back(nullptr);
  GPid child = 0;
  gint output = -1, error_output = -1;
  g_autoptr(GError) error = nullptr;
  sigset_t guarded_signals;
  sigemptyset(&guarded_signals);
  sigaddset(&guarded_signals, SIGTERM);
  sigaddset(&guarded_signals, SIGINT);
  ChildSession session{getpid(), {}};
  if (sigprocmask(SIG_BLOCK, &guarded_signals, &session.signal_mask) < 0)
    throw std::runtime_error("Cannot initialize wallpaper command cancellation");
  if (!g_spawn_async_with_pipes(g_getenv("STILL_PLATFORM_DRIVER_DATA"), argv.data(), nullptr,
        static_cast<GSpawnFlags>(G_SPAWN_SEARCH_PATH | G_SPAWN_DO_NOT_REAP_CHILD | G_SPAWN_CLOEXEC_PIPES),
        child_session, &session, &child, nullptr, &output, &error_output, &error)) {
    sigprocmask(SIG_SETMASK, &session.signal_mask, nullptr);
    throw std::runtime_error("Cannot start wallpaper command: " + std::string(error->message));
  }
  active_process_group = child;
  struct sigaction action{}, previous_term{}, previous_int{};
  action.sa_handler = terminate_command;
  sigemptyset(&action.sa_mask);
  sigaction(SIGTERM, &action, &previous_term);
  sigaction(SIGINT, &action, &previous_int);
  sigprocmask(SIG_SETMASK, &session.signal_mask, nullptr);
  const auto nonblocking = [](int descriptor) {
    const int flags = fcntl(descriptor, F_GETFL);
    return flags >= 0 && fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0;
  };
  std::string text, diagnostic, failure;
  if (!nonblocking(output) || !nonblocking(error_output)) failure = "Cannot initialize wallpaper command pipes";
  const auto deadline = operation_deadline.value_or(
      std::chrono::steady_clock::now() + std::chrono::seconds(command.timeout_seconds));
  bool finished = false;
  while (failure.empty()) {
    struct pollfd descriptors[2] = {{output, POLLIN, 0}, {error_output, POLLIN, 0}};
    if (poll(descriptors, 2, 20) < 0 && errno != EINTR) { failure = "Cannot read wallpaper command output"; break; }
    for (int index = 0; index < 2; ++index) {
      int& descriptor = index == 0 ? output : error_output;
      auto& destination = index == 0 ? text : diagnostic;
      if (descriptor < 0) continue;
      char buffer[4096];
      ssize_t count;
      while ((count = read(descriptor, buffer, sizeof(buffer))) > 0) {
        destination.append(buffer, static_cast<size_t>(count));
        if (destination.size() > 65536) { failure = "Wallpaper command output exceeds 64 KiB"; break; }
      }
      if (count == 0) { close(descriptor); descriptor = -1; }
      else if (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
        failure = "Cannot read wallpaper command output";
      if (!failure.empty()) break;
    }
    if (!failure.empty()) break;
    siginfo_t info{};
    if (waitid(P_PID, static_cast<id_t>(child), &info, WEXITED | WNOHANG | WNOWAIT) != 0 && errno != EINTR) {
      failure = "Cannot wait for wallpaper command"; break;
    }
    finished = info.si_pid == child;
    if (finished && output < 0 && error_output < 0) break;
    if (std::chrono::steady_clock::now() >= deadline) { failure = "Wallpaper command timed out"; break; }
  }
  // A successful setter may leave inherited children after closing its pipes.
  // The leader is still reserved by WNOWAIT, so cleanup cannot hit a reused PID.
  kill(-child, SIGKILL);
  if (output >= 0) close(output);
  if (error_output >= 0) close(error_output);
  int status = 0;
  while (waitpid(child, &status, 0) < 0 && errno == EINTR) {}
  active_process_group = 0;
  sigaction(SIGTERM, &previous_term, nullptr);
  sigaction(SIGINT, &previous_int, nullptr);
  g_spawn_close_pid(child);
  if (!failure.empty()) throw std::runtime_error(failure);
  if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
    const auto code = WIFEXITED(status) ? std::to_string(WEXITSTATUS(status)) : "signal";
    throw std::runtime_error("Wallpaper command failed (" + code + "): " + diagnostic);
  }
  if (!g_utf8_validate(text.data(), static_cast<gssize>(text.size()), nullptr))
    throw std::runtime_error("Wallpaper query returned invalid UTF-8");
  return text;
}
}  // namespace custom_wallpaper
#endif
