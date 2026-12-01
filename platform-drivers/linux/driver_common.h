#ifndef STILL_LINUX_DRIVER_COMMON_H_
#define STILL_LINUX_DRIVER_COMMON_H_

#include <fcntl.h>
#include <gio/gio.h>
#include <glib.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <algorithm>
#include <cerrno>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace linux_driver {

inline std::string to_lower(std::string value) {
  for (char& ch : value) ch = g_ascii_tolower(ch);
  return value;
}

inline std::string trim(std::string value) {
  while (!value.empty() && g_ascii_isspace(value.front())) value.erase(0, 1);
  while (!value.empty() && g_ascii_isspace(value.back())) value.pop_back();
  return value;
}

inline std::string env_or_empty(const char* name) {
  const gchar* value = g_getenv(name);
  return value == nullptr ? "" : value;
}

inline std::vector<std::string> desktop_tokens() {
  std::vector<std::string> tokens;
  for (const char* var :
       {"XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "DESKTOP_SESSION", "GDMSESSION"}) {
    std::istringstream stream(to_lower(env_or_empty(var)));
    std::string token;
    while (std::getline(stream, token, ':')) {
      token = trim(token);
      if (!token.empty()) tokens.push_back(token);
    }
  }
  return tokens;
}

inline bool has_desktop_token(const std::vector<std::string>& tokens,
                              const std::string& needle) {
  for (const auto& token : tokens) {
    if (token == needle || token.find(needle) != std::string::npos) return true;
  }
  return false;
}

inline bool is_wayland_session() {
  const std::string session = to_lower(env_or_empty("XDG_SESSION_TYPE"));
  if (session == "wayland") return true;
  return !env_or_empty("WAYLAND_DISPLAY").empty() ||
         !env_or_empty("HYPRLAND_INSTANCE_SIGNATURE").empty() ||
         !env_or_empty("SWAYSOCK").empty() ||
         !env_or_empty("NIRI_SOCKET").empty() ||
         !env_or_empty("SCROLLSOCK").empty() ||
         !env_or_empty("RIVER_SOCKET").empty();
}

inline bool is_x11_session() {
  const std::string session = to_lower(env_or_empty("XDG_SESSION_TYPE"));
  if (session == "x11") return true;
  return !env_or_empty("DISPLAY").empty();
}

inline bool command_exists(const char* command) {
  g_autofree gchar* path = g_find_program_in_path(command);
  return path != nullptr;
}

inline std::string find_first_command(const std::vector<const char*>& candidates) {
  for (const char* candidate : candidates) {
    if (command_exists(candidate)) return candidate;
  }
  return "";
}

inline bool capture_command(const std::vector<std::string>& command,
                            std::string* standard_output, std::string* error) {
  if (command.empty()) {
    if (error != nullptr) *error = "Empty command";
    return false;
  }
  std::vector<gchar*> arguments;
  arguments.reserve(command.size() + 1);
  for (const std::string& value : command) {
    arguments.push_back(const_cast<gchar*>(value.c_str()));
  }
  arguments.push_back(nullptr);
  gint exit_status = 0;
  g_autofree gchar* standard_error = nullptr;
  g_autoptr(GError) spawn_error = nullptr;
  g_autofree gchar* output = nullptr;
  if (!g_spawn_sync(nullptr, arguments.data(), nullptr, G_SPAWN_SEARCH_PATH,
                    nullptr, nullptr, &output, &standard_error, &exit_status,
                    &spawn_error)) {
    if (error != nullptr) *error = spawn_error->message;
    return false;
  }
  if (!g_spawn_check_wait_status(exit_status, &spawn_error)) {
    if (error != nullptr) {
      *error = standard_error != nullptr && std::strlen(standard_error) > 0
                   ? trim(standard_error)
                   : spawn_error->message;
    }
    return false;
  }
  if (standard_output != nullptr) {
    *standard_output = output == nullptr ? "" : output;
  }
  return true;
}

inline bool run_command(const std::vector<std::string>& command, std::string* error) {
  return capture_command(command, nullptr, error);
}

inline bool validate_image_file(const std::string& image_path, std::string* error) {
  if (image_path.empty() || image_path.find('\0') != std::string::npos ||
      !g_path_is_absolute(image_path.c_str()) ||
      !g_file_test(image_path.c_str(), G_FILE_TEST_IS_REGULAR)) {
    if (error != nullptr) *error = "Wallpaper path must be an existing absolute file";
    return false;
  }
  return true;
}

inline bool validate_display_id(const std::string& display_id, std::string* error) {
  if (display_id.empty() || display_id == "all") return true;
  if (display_id.size() > 128 || display_id == "." || display_id == ".." ||
      display_id.find("..") != std::string::npos) {
    if (error != nullptr) *error = "Invalid display identifier";
    return false;
  }
  for (unsigned char ch : display_id) {
    if (ch < 0x20 || ch == 0x7f || ch == '/' || ch == '\\') {
      if (error != nullptr) *error = "Invalid display identifier";
      return false;
    }
  }
  return true;
}

inline std::string path_to_file_uri(const std::string& image_path) {
  g_autofree gchar* uri_value = g_filename_to_uri(image_path.c_str(), nullptr, nullptr);
  return uri_value == nullptr ? "" : uri_value;
}

inline std::string file_path_from_uri_or_quoted(const std::string& raw) {
  std::string value = trim(raw);
  if (value.size() >= 2 &&
      ((value.front() == '\'' && value.back() == '\'') ||
       (value.front() == '"' && value.back() == '"'))) {
    value = value.substr(1, value.size() - 2);
  }
  if (value.rfind("file://", 0) != 0) return value;
  g_autofree gchar* path = g_filename_from_uri(value.c_str(), nullptr, nullptr);
  return path == nullptr ? "" : path;
}

inline std::string escape_quoted_string(const std::string& value) {
  std::string result = "\"";
  const char* hex = "0123456789abcdef";
  for (unsigned char ch : value) {
    if (ch == '"' || ch == '\\') result += '\\';
    if (ch < 0x20) {
      result += "\\u00";
      result += hex[ch >> 4];
      result += hex[ch & 15];
    } else {
      result += static_cast<char>(ch);
    }
  }
  return result + '"';
}

inline std::string escape_lua_string(const std::string& value) {
  std::string result = "\"";
  const char* hex = "0123456789abcdef";
  for (unsigned char ch : value) {
    if (ch == '\\' || ch == '"') {
      result += '\\';
      result += static_cast<char>(ch);
    } else if (ch == '\n') {
      result += "\\n";
    } else if (ch == '\r') {
      result += "\\r";
    } else if (ch < 0x20 || ch == 0x7f) {
      result += "\\x";
      result += hex[ch >> 4];
      result += hex[ch & 15];
    } else {
      result += static_cast<char>(ch);
    }
  }
  return result + '"';
}

inline std::filesystem::path xdg_config_home() {
  const std::string xdg = env_or_empty("XDG_CONFIG_HOME");
  if (!xdg.empty() && g_path_is_absolute(xdg.c_str())) return xdg;
  const std::string home = env_or_empty("HOME");
  if (!home.empty() && g_path_is_absolute(home.c_str())) {
    return std::filesystem::path(home) / ".config";
  }
  return {};
}

inline std::filesystem::path runtime_state_dir() {
  for (const char* var : {"STILL_PLATFORM_DRIVER_DATA", "XDG_RUNTIME_DIR"}) {
    const std::string dir = env_or_empty(var);
    if (!dir.empty() && g_path_is_absolute(dir.c_str())) {
      std::error_code ec;
      std::filesystem::create_directories(dir, ec);
      if (!ec && access(dir.c_str(), W_OK) == 0) return dir;
    }
  }
  const std::filesystem::path fallback =
      std::filesystem::path("/tmp") / ("still-driver-" + std::to_string(geteuid()));
  std::error_code ec;
  std::filesystem::create_directories(fallback, ec);
  chmod(fallback.c_str(), 0700);
  return fallback;
}

inline bool atomic_write_file(const std::filesystem::path& path,
                              const std::string& contents, std::string* error) {
  std::error_code ec;
  std::filesystem::create_directories(path.parent_path(), ec);
  if (ec) {
    if (error != nullptr) *error = "Cannot create directory: " + ec.message();
    return false;
  }
  const std::filesystem::path temp =
      path.parent_path() / (path.filename().string() + ".tmp." + std::to_string(getpid()));
  const int fd = open(temp.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
  if (fd < 0) {
    if (error != nullptr) *error = "Cannot open temporary file: " + std::string(g_strerror(errno));
    return false;
  }
  size_t written = 0;
  while (written < contents.size()) {
    const ssize_t count = write(fd, contents.data() + written, contents.size() - written);
    if (count < 0) {
      if (errno == EINTR) continue;
      const int err = errno;
      close(fd);
      unlink(temp.c_str());
      if (error != nullptr) *error = "Cannot write file: " + std::string(g_strerror(err));
      return false;
    }
    written += static_cast<size_t>(count);
  }
  if (close(fd) != 0) {
    const int err = errno;
    unlink(temp.c_str());
    if (error != nullptr) *error = "Cannot close file: " + std::string(g_strerror(err));
    return false;
  }
  std::filesystem::rename(temp, path, ec);
  if (ec) {
    unlink(temp.c_str());
    if (error != nullptr) *error = "Cannot rename file: " + ec.message();
    return false;
  }
  return true;
}

inline bool read_small_file(const std::filesystem::path& path, std::string* out) {
  std::ifstream input(path, std::ios::binary);
  if (!input) return false;
  std::ostringstream buffer;
  buffer << input.rdbuf();
  *out = buffer.str();
  return !input.bad();
}

// Preserves all unrelated sections, comments, and keys in an INI-style file
// while updating or inserting |updates| inside [|section|] (or top-level if empty).
inline bool upsert_ini_section_keys(const std::filesystem::path& path,
                                    const std::string& section,
                                    const std::vector<std::pair<std::string, std::string>>& updates,
                                    std::string* error,
                                    const std::string& separator = "=") {
  std::string existing;
  read_small_file(path, &existing);
  std::vector<std::string> lines;
  if (!existing.empty()) {
    std::istringstream stream(existing);
    std::string line;
    while (std::getline(stream, line)) {
      if (!line.empty() && line.back() == '\r') line.pop_back();
      lines.push_back(line);
    }
  }
  std::map<std::string, std::string> remaining(updates.begin(), updates.end());
  std::vector<std::string> output;
  bool in_target = section.empty();
  bool found_section = section.empty();
  auto flush_remaining = [&]() {
    for (const auto& kv : updates) {
      auto it = remaining.find(kv.first);
      if (it != remaining.end()) {
        output.push_back(kv.first + separator + kv.second);
        remaining.erase(it);
      }
    }
  };
  for (const auto& line : lines) {
    const std::string trimmed = trim(line);
    if (!section.empty() && trimmed.size() >= 2 && trimmed.front() == '[' &&
        trimmed.back() == ']') {
      if (in_target) flush_remaining();
      const std::string header = trim(trimmed.substr(1, trimmed.size() - 2));
      in_target = (header == section);
      if (in_target) found_section = true;
      output.push_back(line);
      continue;
    }
    if (in_target && !trimmed.empty() && trimmed.front() != '#' && trimmed.front() != ';') {
      const size_t eq = trimmed.find('=');
      if (eq != std::string::npos) {
        const std::string key = trim(trimmed.substr(0, eq));
        auto it = remaining.find(key);
        if (it != remaining.end()) {
          output.push_back(key + separator + it->second);
          remaining.erase(it);
          continue;
        }
      }
    }
    output.push_back(line);
  }
  if (in_target) {
    flush_remaining();
  } else if (!found_section) {
    if (!output.empty() && !output.back().empty()) output.emplace_back("");
    output.push_back("[" + section + "]");
    flush_remaining();
  }
  std::ostringstream joined;
  for (const auto& line : output) joined << line << '\n';
  return atomic_write_file(path, joined.str(), error);
}

inline std::string read_ini_section_key(const std::filesystem::path& path,
                                        const std::string& section,
                                        const std::string& target_key) {
  std::string contents;
  if (!read_small_file(path, &contents)) return "";
  std::istringstream stream(contents);
  std::string line;
  bool in_target = section.empty();
  while (std::getline(stream, line)) {
    const std::string trimmed = trim(line);
    if (trimmed.empty() || trimmed.front() == '#' || trimmed.front() == ';') continue;
    if (!section.empty() && trimmed.size() >= 2 && trimmed.front() == '[' &&
        trimmed.back() == ']') {
      in_target = (trim(trimmed.substr(1, trimmed.size() - 2)) == section);
      continue;
    }
    if (!in_target) continue;
    const size_t eq = trimmed.find('=');
    if (eq == std::string::npos) continue;
    if (trim(trimmed.substr(0, eq)) == target_key) {
      return file_path_from_uri_or_quoted(trimmed.substr(eq + 1));
    }
  }
  return "";
}

inline std::vector<std::string> read_proc_cmdline(pid_t pid) {
  std::vector<std::string> args;
  std::string raw;
  if (!read_small_file("/proc/" + std::to_string(pid) + "/cmdline", &raw)) return args;
  size_t start = 0;
  while (start < raw.size()) {
    size_t end = raw.find('\0', start);
    if (end == std::string::npos) end = raw.size();
    args.push_back(raw.substr(start, end - start));
    start = end + 1;
  }
  return args;
}

inline bool pid_matches_program(pid_t pid, const std::string& expected_program) {
  if (pid <= 1 || kill(pid, 0) != 0) return false;
  std::string process_state;
  if (read_small_file("/proc/" + std::to_string(pid) + "/stat", &process_state)) {
    const auto end = process_state.rfind(')');
    if (end != std::string::npos && end + 2 < process_state.size() &&
        (process_state[end + 2] == 'Z' || process_state[end + 2] == 'X')) return false;
  }
  const auto cmdline = read_proc_cmdline(pid);
  if (!cmdline.empty()) {
    const std::string argv0 = std::filesystem::path(cmdline.front()).filename().string();
    if (argv0 == expected_program) return true;
    // Handle script interpreters (e.g. bash/python wrapper for mocked binaries in tests).
    for (size_t i = 1; i < std::min<size_t>(cmdline.size(), 3); ++i) {
      if (std::filesystem::path(cmdline[i]).filename().string() == expected_program) return true;
    }
  }
  std::string comm;
  if (read_small_file("/proc/" + std::to_string(pid) + "/comm", &comm)) {
    return trim(comm) == expected_program;
  }
  return false;
}

inline bool process_running_with_arg(const std::string& program, const std::string& required_arg) {
  std::error_code ec;
  for (const auto& entry : std::filesystem::directory_iterator("/proc", ec)) {
    const std::string name = entry.path().filename().string();
    if (name.empty() || !std::all_of(name.begin(), name.end(), [](unsigned char c) { return g_ascii_isdigit(c); })) {
      continue;
    }
    pid_t pid = 0;
    try { pid = static_cast<pid_t>(std::stol(name)); } catch (...) { continue; }
    if (!pid_matches_program(pid, program)) continue;
    if (required_arg.empty()) return true;
    const auto args = read_proc_cmdline(pid);
    if (std::find(args.begin(), args.end(), required_arg) != args.end()) return true;
  }
  return false;
}

inline void terminate_managed_pid_file(const std::filesystem::path& pid_file,
                                       const std::string& expected_program) {
  std::string raw;
  if (!read_small_file(pid_file, &raw)) return;
  std::istringstream stream(raw);
  pid_t old_pid = 0;
  stream >> old_pid;
  if (old_pid > 1 && pid_matches_program(old_pid, expected_program)) {
    kill(old_pid, SIGTERM);
    for (int attempt = 0; attempt < 20; ++attempt) {
      if (kill(old_pid, 0) != 0) break;
      usleep(10000);
    }
    if (kill(old_pid, 0) == 0 && pid_matches_program(old_pid, expected_program)) {
      kill(old_pid, SIGKILL);
    }
  }
  std::error_code ec;
  std::filesystem::remove(pid_file, ec);
}

inline bool spawn_detached_managed(const std::string& program,
                                   const std::vector<std::string>& command,
                                   const std::string& display_key,
                                   std::string* error,
                                   bool kill_all_pid = true,
                                   bool allow_early_exit = false) {
  if (command.empty()) {
    if (error != nullptr) *error = "Empty detached command";
    return false;
  }

  // Resolve executable and construct argv BEFORE fork() so the child performs
  // zero heap allocations after multithreaded GTK/GDBus initialization.
  std::string resolved_exec = command[0];
  if (resolved_exec.find('/') == std::string::npos) {
    g_autofree gchar* found = g_find_program_in_path(resolved_exec.c_str());
    if (found == nullptr) {
      if (error != nullptr) *error = "Cannot find executable in PATH: " + resolved_exec;
      return false;
    }
    resolved_exec = found;
  }
  std::vector<char*> argv;
  argv.reserve(command.size() + 1);
  for (const auto& arg : command) argv.push_back(const_cast<char*>(arg.c_str()));
  argv.push_back(nullptr);
  const char* exec_path = resolved_exec.c_str();
  char* const* exec_argv = argv.data();

  const std::filesystem::path dir = runtime_state_dir();
  const std::string prefix = "still-" + program + "-";
  const std::string target_key = display_key.empty() ? "all" : display_key;
  const std::filesystem::path pid_file = dir / (prefix + target_key + ".pid");

  std::vector<std::filesystem::path> old_pid_files;
  if (target_key == "all") {
    std::error_code ec;
    for (const auto& entry : std::filesystem::directory_iterator(dir, ec)) {
      const std::string name = entry.path().filename().string();
      if (name.rfind(prefix, 0) == 0 && name.size() > 4 &&
          name.substr(name.size() - 4) == ".pid") {
        old_pid_files.push_back(entry.path());
      }
    }
  } else {
    old_pid_files.push_back(pid_file);
    if (kill_all_pid) {
      const auto all_file = dir / (prefix + "all.pid");
      if (std::filesystem::exists(all_file)) old_pid_files.push_back(all_file);
    }
  }

  // Capture old PIDs before launching the new daemon so we can seamlessly replace them.
  std::vector<std::pair<std::filesystem::path, pid_t>> old_pids;
  for (const auto& file : old_pid_files) {
    std::string raw;
    if (read_small_file(file, &raw)) {
      pid_t old_pid = 0;
      std::istringstream(raw) >> old_pid;
      if (old_pid > 1) old_pids.push_back({file, old_pid});
    }
  }

  int status_pipe[2] = {-1, -1};
  int pid_pipe[2] = {-1, -1};
  if (pipe2(status_pipe, O_CLOEXEC) != 0 || pipe2(pid_pipe, O_CLOEXEC) != 0) {
    if (status_pipe[0] >= 0) { close(status_pipe[0]); close(status_pipe[1]); }
    if (error != nullptr) *error = "Cannot create pipes for detached wallpaper process";
    return false;
  }

  // Double-fork so the daemon is reparented to init/subreaper with zero zombies.
  const pid_t first = fork();
  if (first < 0) {
    close(status_pipe[0]); close(status_pipe[1]);
    close(pid_pipe[0]); close(pid_pipe[1]);
    if (error != nullptr) *error = "Cannot fork detached wallpaper process";
    return false;
  }
  if (first == 0) {
    close(status_pipe[0]);
    close(pid_pipe[0]);
    setsid();
    const pid_t second = fork();
    if (second < 0) {
      const int err = errno;
      if (write(status_pipe[1], &err, sizeof(err)) < 0) {}
      _exit(127);
    }
    if (second > 0) {
      if (write(pid_pipe[1], &second, sizeof(second)) < 0) {}
      _exit(0);
    }
    close(pid_pipe[1]);
    const int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
      dup2(devnull, STDIN_FILENO);
      dup2(devnull, STDOUT_FILENO);
      dup2(devnull, STDERR_FILENO);
      if (devnull > STDERR_FILENO) close(devnull);
    }
    execv(exec_path, exec_argv);
    const int err = errno;
    if (write(status_pipe[1], &err, sizeof(err)) < 0) {}
    _exit(127);
  }

  close(status_pipe[1]);
  close(pid_pipe[1]);
  int first_status = 0;
  while (waitpid(first, &first_status, 0) < 0 && errno == EINTR) {}

  auto read_exact_eintr = [](int fd, void* dst, size_t len) -> ssize_t {
    size_t total = 0;
    auto* bytes = static_cast<unsigned char*>(dst);
    while (total < len) {
      const ssize_t n = read(fd, bytes + total, len - total);
      if (n < 0) {
        if (errno == EINTR) continue;
        return -1;
      }
      if (n == 0) break;
      total += static_cast<size_t>(n);
    }
    return static_cast<ssize_t>(total);
  };

  pid_t daemon_pid = 0;
  const ssize_t pid_bytes = read_exact_eintr(pid_pipe[0], &daemon_pid, sizeof(daemon_pid));
  close(pid_pipe[0]);

  int exec_errno = 0;
  const ssize_t err_bytes = read_exact_eintr(status_pipe[0], &exec_errno, sizeof(exec_errno));
  close(status_pipe[0]);

  if (err_bytes > 0 || pid_bytes != static_cast<ssize_t>(sizeof(daemon_pid)) || daemon_pid <= 1) {
    if (error != nullptr) {
      *error = "Cannot launch " + program + ": " +
               (exec_errno != 0 ? std::string(g_strerror(exec_errno)) : "spawn failed");
    }
    return false;
  }

  // exec success does not mean the Wayland/X11 client could initialise. Preserve
  // the previous wallpaper if the replacement exits during protocol/image setup
  // (unless the tool legitimately completes one-shot setup like icewmbg).
  bool still_running = true;
  for (int attempt = 0; attempt < 10; ++attempt) {
    usleep(10000);
    if (!pid_matches_program(daemon_pid, program)) {
      if (allow_early_exit) {
        still_running = false;
        break;
      }
      if (error != nullptr) *error = program + " exited before its wallpaper session became ready";
      return false;
    }
  }

  // Terminate previous daemon instance(s) after the new instance has started.
  for (const auto& entry : old_pids) {
    if (entry.second != daemon_pid && pid_matches_program(entry.second, program)) {
      kill(entry.second, SIGTERM);
      for (int attempt = 0; attempt < 20; ++attempt) {
        if (kill(entry.second, 0) != 0) break;
        usleep(10000);
      }
      if (kill(entry.second, 0) == 0 && pid_matches_program(entry.second, program)) {
        kill(entry.second, SIGKILL);
      }
    }
    if (entry.first != pid_file) {
      std::error_code ec;
      std::filesystem::remove(entry.first, ec);
    }
  }
  if (!still_running) {
    std::error_code ec;
    std::filesystem::remove(pid_file, ec);
    return true;
  }

  return atomic_write_file(pid_file, std::to_string(daemon_pid) + "\n", error);
}

inline std::string gnome_placement(const std::string& placement) {
  if (placement == "fit") return "scaled";
  if (placement == "stretch") return "stretched";
  if (placement == "center") return "centered";
  if (placement == "tile") return "wallpaper";
  return "zoom";
}

inline int xfce_image_style(const std::string& placement) {
  if (placement == "fit") return 4;
  if (placement == "stretch") return 3;
  if (placement == "center") return 1;
  if (placement == "tile") return 2;
  return 5;  // Zoomed (fill)
}

inline int kde_fill_mode(const std::string& placement) {
  if (placement == "fit") return 1;      // Scaled, Keep Proportions
  if (placement == "stretch") return 0;  // Scaled (stretch)
  if (placement == "center") return 6;   // Centered
  if (placement == "tile") return 3;     // Tiled
  return 2;                              // Scaled and Cropped (fill)
}

inline std::string pcmanfm_mode(const std::string& placement) {
  if (placement == "fit") return "fit";
  if (placement == "stretch") return "stretch";
  if (placement == "center") return "center";
  if (placement == "tile") return "tile";
  return "crop";
}

inline std::string cosmic_scaling_mode(const std::string& placement) {
  if (placement == "fit") return "Fit";
  if (placement == "stretch") return "Stretch";
  return "Zoom";
}

}  // namespace linux_driver

#endif  // STILL_LINUX_DRIVER_COMMON_H_
