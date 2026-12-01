#ifndef STILL_DRIVER_JSON_H_
#define STILL_DRIVER_JSON_H_

#include <cmath>
#include <cstdint>
#include <iomanip>
#include <map>
#include <sstream>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <variant>
#include <vector>

// Small protocol value type shared by the independent native drivers.
class Json {
 public:
  using Array = std::vector<Json>;
  using Object = std::map<std::string, Json>;
  using Data = std::variant<std::nullptr_t, bool, int64_t, double, std::string,
                            Array, Object>;
  Json() : data_(nullptr) {}
  Json(std::nullptr_t) : data_(nullptr) {}
  Json(bool value) : data_(value) {}
  Json(int64_t value) : data_(value) {}
  Json(double value) : data_(value) {}
  Json(const char* value) : data_(std::string(value == nullptr ? "" : value)) {}
  Json(std::string value) : data_(std::move(value)) {}
  Json(Array value) : data_(std::move(value)) {}
  Json(Object value) : data_(std::move(value)) {}
  Json& operator[](const std::string& name) { return std::get<Object>(data_)[name]; }
  void append(Json value) { std::get<Array>(data_).push_back(std::move(value)); }
  const Object& object() const { return std::get<Object>(data_); }
  const Array& array() const { return std::get<Array>(data_); }
  const std::string& string() const { return std::get<std::string>(data_); }
  int64_t integer() const { return std::get<int64_t>(data_); }
  double number() const {
    return std::holds_alternative<double>(data_)
               ? std::get<double>(data_)
               : static_cast<double>(std::get<int64_t>(data_));
  }
  bool boolean() const { return std::get<bool>(data_); }
  bool is_null() const { return std::holds_alternative<std::nullptr_t>(data_); }
  bool is_bool() const { return std::holds_alternative<bool>(data_); }
  bool is_number() const {
    return std::holds_alternative<int64_t>(data_) ||
           std::holds_alternative<double>(data_);
  }
  bool is_string() const { return std::holds_alternative<std::string>(data_); }
  bool is_array() const { return std::holds_alternative<Array>(data_); }
  bool is_object() const { return std::holds_alternative<Object>(data_); }
  const Data& data() const { return data_; }
  const Json& at(const std::string& name) const { return object().at(name); }
  std::string encode() const {
    std::ostringstream output;
    write(output);
    return output.str();
  }

 private:
  static void quote(std::ostream& output, const std::string& value) {
    constexpr char hex[] = "0123456789abcdef";
    output << '"';
    for (const unsigned char byte : value) {
      if (byte == '"' || byte == '\\') output << '\\' << static_cast<char>(byte);
      else if (byte < 0x20) output << "\\u00" << hex[byte >> 4] << hex[byte & 15];
      else output << static_cast<char>(byte);
    }
    output << '"';
  }
  void write(std::ostream& output) const {
    std::visit([&output](const auto& value) {
      using T = std::decay_t<decltype(value)>;
      if constexpr (std::is_same_v<T, std::nullptr_t>) output << "null";
      else if constexpr (std::is_same_v<T, bool>) output << (value ? "true" : "false");
      else if constexpr (std::is_same_v<T, std::string>) quote(output, value);
      else if constexpr (std::is_same_v<T, double>) {
        if (!std::isfinite(value)) throw std::runtime_error("Non-finite JSON number");
        output << std::setprecision(17) << value;
      } else if constexpr (std::is_same_v<T, int64_t>) output << value;
      else {
        constexpr bool object = std::is_same_v<T, Object>;
        output << (object ? '{' : '[');
        bool first = true;
        for (const auto& entry : value) {
          if (!first) output << ',';
          first = false;
          if constexpr (object) {
            quote(output, entry.first);
            output << ':';
            entry.second.write(output);
          } else entry.write(output);
        }
        output << (object ? '}' : ']');
      }
    }, data_);
  }
  Data data_;
};

inline Json json_map() { return Json::Object{}; }
inline Json json_list() { return Json::Array{}; }
inline Json json_string(const char* value) { return value; }
inline Json json_bool(bool value) { return value; }
inline Json json_int(int64_t value) { return value; }
inline Json json_float(double value) { return value; }
inline Json json_ref(const Json& value) { return value; }
inline void json_set(Json& target, const char* key, Json value) { target[key] = std::move(value); }
inline void json_append(Json& target, Json value) { target.append(std::move(value)); }

#endif
