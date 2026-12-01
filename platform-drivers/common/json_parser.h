#ifndef STILL_DRIVER_JSON_PARSER_H_
#define STILL_DRIVER_JSON_PARSER_H_

#include <charconv>
#include <filesystem>
#include <fstream>
#include <locale>
#include <limits>
#include "json.h"

// Snapshot input is a bounded data document, never executable command text.
class JsonParser {
 public:
  static constexpr size_t maximum_bytes = 1024 * 1024;
  explicit JsonParser(const std::string& input) : input_(input) {
    if (input.size() > maximum_bytes) fail();
    validate_utf8(input);
  }
  Json parse() {
    Json value = read_value(0);
    whitespace();
    if (position_ != input_.size()) fail();
    return value;
  }

 private:
  [[noreturn]] static void fail() { throw std::runtime_error("Invalid snapshot JSON"); }
  static void validate_utf8(const std::string& input) {
    for (size_t i = 0; i < input.size();) {
      const auto first = static_cast<unsigned char>(input[i++]);
      if (first < 0x80) continue;
      size_t remaining = 0;
      uint32_t value = 0, minimum = 0;
      if (first >= 0xc2 && first <= 0xdf) { remaining = 1; value = first & 31; minimum = 0x80; }
      else if (first >= 0xe0 && first <= 0xef) { remaining = 2; value = first & 15; minimum = 0x800; }
      else if (first >= 0xf0 && first <= 0xf4) { remaining = 3; value = first & 7; minimum = 0x10000; }
      else fail();
      if (remaining > input.size() - i) fail();
      while (remaining-- > 0) {
        const auto next = static_cast<unsigned char>(input[i++]);
        if ((next & 0xc0) != 0x80) fail();
        value = (value << 6) | (next & 63);
      }
      if (value < minimum || value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff)) fail();
    }
  }
  void whitespace() {
    while (position_ < input_.size() &&
           (input_[position_] == ' ' || input_[position_] == '\t' ||
            input_[position_] == '\r' || input_[position_] == '\n')) ++position_;
  }
  bool take(char value) {
    if (position_ < input_.size() && input_[position_] == value) { ++position_; return true; }
    return false;
  }
  void expect(char value) { if (!take(value)) fail(); }
  uint32_t hex4() {
    uint32_t value = 0;
    for (int i = 0; i < 4; ++i) {
      if (position_ == input_.size()) fail();
      const char c = input_[position_++];
      const int digit = c >= '0' && c <= '9' ? c - '0' :
          c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
      if (digit < 0) fail();
      value = value * 16 + static_cast<uint32_t>(digit);
    }
    return value;
  }
  static void append_codepoint(std::string& output, uint32_t value) {
    if (value < 0x80) output += static_cast<char>(value);
    else if (value < 0x800) {
      output += static_cast<char>(0xc0 | (value >> 6));
      output += static_cast<char>(0x80 | (value & 63));
    } else if (value < 0x10000) {
      output += static_cast<char>(0xe0 | (value >> 12));
      output += static_cast<char>(0x80 | ((value >> 6) & 63));
      output += static_cast<char>(0x80 | (value & 63));
    } else {
      output += static_cast<char>(0xf0 | (value >> 18));
      output += static_cast<char>(0x80 | ((value >> 12) & 63));
      output += static_cast<char>(0x80 | ((value >> 6) & 63));
      output += static_cast<char>(0x80 | (value & 63));
    }
  }
  std::string read_string() {
    expect('"');
    std::string value;
    while (position_ < input_.size()) {
      const auto c = static_cast<unsigned char>(input_[position_++]);
      if (c == '"') return value;
      if (c < 0x20) fail();
      if (c != '\\') { value += static_cast<char>(c); continue; }
      if (position_ == input_.size()) fail();
      switch (input_[position_++]) {
        case '"': value += '"'; break;
        case '\\': value += '\\'; break;
        case '/': value += '/'; break;
        case 'b': value += '\b'; break;
        case 'f': value += '\f'; break;
        case 'n': value += '\n'; break;
        case 'r': value += '\r'; break;
        case 't': value += '\t'; break;
        case 'u': {
          uint32_t point = hex4();
          if (point >= 0xd800 && point <= 0xdbff) {
            expect('\\'); expect('u');
            const auto low = hex4();
            if (low < 0xdc00 || low > 0xdfff) fail();
            point = 0x10000 + ((point - 0xd800) << 10) + low - 0xdc00;
          } else if (point >= 0xdc00 && point <= 0xdfff) fail();
          append_codepoint(value, point);
          break;
        }
        default: fail();
      }
    }
    fail();
  }
  Json read_number() {
    const auto begin = position_;
    take('-');
    if (!take('0')) {
      if (position_ == input_.size() || input_[position_] < '1' || input_[position_] > '9') fail();
      while (position_ < input_.size() && input_[position_] >= '0' && input_[position_] <= '9') ++position_;
    }
    bool integral = true;
    for (const char section : {'.', 'e'}) {
      if (take(section) || (section == 'e' && take('E'))) {
        integral = false;
        if (section == 'e' && !take('+')) take('-');
        const auto digits = position_;
        while (position_ < input_.size() && input_[position_] >= '0' && input_[position_] <= '9') ++position_;
        if (digits == position_) fail();
      }
    }
    const auto text = input_.substr(begin, position_ - begin);
    if (integral) {
      int64_t value = 0;
      const auto result = std::from_chars(text.data(), text.data() + text.size(), value);
      if (result.ec != std::errc()) fail();
      return value;
    }
    std::istringstream stream(text);
    stream.imbue(std::locale::classic());
    double value = 0;
    stream >> value;
    if (!stream || !std::isfinite(value)) fail();
    return value;
  }
  Json read_value(size_t depth) {
    if (depth > 32) fail();
    whitespace();
    if (position_ == input_.size()) fail();
    if (input_[position_] == '"') return read_string();
    if (take('{')) {
      Json::Object values;
      whitespace();
      if (take('}')) return values;
      do {
        whitespace();
        const auto key = read_string();
        whitespace(); expect(':');
        if (!values.emplace(key, read_value(depth + 1)).second) fail();
        whitespace();
        if (take('}')) return values;
      } while (take(','));
      fail();
    }
    if (take('[')) {
      Json::Array values;
      whitespace();
      if (take(']')) return values;
      do {
        values.push_back(read_value(depth + 1));
        whitespace();
        if (take(']')) return values;
      } while (take(','));
      fail();
    }
    for (const auto& literal : {std::string("true"), std::string("false"), std::string("null")}) {
      if (input_.compare(position_, literal.size(), literal) == 0) {
        position_ += literal.size();
        if (literal == "null") return nullptr;
        return literal == "true";
      }
    }
    return read_number();
  }
  const std::string input_;
  size_t position_ = 0;
};

inline Json read_snapshot_file(const std::filesystem::path& path) {
  if (!path.is_absolute() || !std::filesystem::is_regular_file(std::filesystem::symlink_status(path)) ||
      std::filesystem::file_size(path) > JsonParser::maximum_bytes)
    throw std::runtime_error("Snapshot must be a bounded, regular absolute file");
#ifndef _WIN32
  if ((std::filesystem::status(path).permissions() & std::filesystem::perms::mask) !=
      (std::filesystem::perms::owner_read | std::filesystem::perms::owner_write))
    throw std::runtime_error("Snapshot must be a private 0600 file");
#endif
  std::ifstream file(path, std::ios::binary);
  if (!file) throw std::runtime_error("Cannot read snapshot file");
  std::string contents;
  char buffer[4096];
  while (file.read(buffer, sizeof(buffer)) || file.gcount() != 0) {
    contents.append(buffer, static_cast<size_t>(file.gcount()));
    if (contents.size() > JsonParser::maximum_bytes) throw std::runtime_error("Snapshot is too large");
  }
  if (file.bad()) throw std::runtime_error("Cannot read snapshot file");
  return JsonParser(contents).parse();
}
#endif
