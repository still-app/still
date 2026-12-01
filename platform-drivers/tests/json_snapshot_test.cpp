#include <functional>
#include <iostream>
#include "../common/json_parser.h"

namespace {
void require(bool value) { if (!value) throw std::runtime_error("JSON snapshot test failed"); }
void rejects(const std::string& input) {
  bool rejected = false;
  try { JsonParser(input).parse(); } catch (const std::exception&) { rejected = true; }
  require(rejected);
}
}

int main() {
  try {
    const auto value = JsonParser(R"({"schemaVersion":1,"options":{"clipping":true,"empty":null},"displays":[{"id":"DP-1","imagePath":"C:\\图片\\a \"quote\".png"}],"unicode":"\ud83c\udf0a"})").parse();
    require(value.at("schemaVersion").integer() == 1);
    require(value.at("options").at("clipping").boolean());
    require(value.at("options").at("empty").is_null());
    require(value.at("displays").array().front().at("imagePath").string() == "C:\\图片\\a \"quote\".png");
    require(JsonParser(value.encode()).parse().encode() == value.encode());
    require(JsonParser("-9223372036854775808").parse().integer() == std::numeric_limits<int64_t>::min());
    require(JsonParser("1.25e+2").parse().encode() == "125");
    for (const auto& invalid : {"", "null false", "{\"a\":1,\"a\":2}", "[1,]", "{\"a\":}",
          "01", "-01", "1.", "1e", "+1", "NaN", "1e999", "9223372036854775808",
          "\"\\ud800\"", "\"\\udc00\"", "\"\\ud800\\u1234\"", "\"\\x20\""}) rejects(invalid);
    rejects(std::string("\"\xc0\xaf\""));
    rejects(std::string("\"\xed\xa0\x80\""));
    rejects(std::string("\"bad\ntext\""));
    rejects(std::string(34, '[') + "0" + std::string(34, ']'));
    rejects(std::string(JsonParser::maximum_bytes + 1, ' '));
    std::cout << "Bounded snapshot JSON, Unicode, strict types and malformed input passed\n";
    return 0;
  } catch (const std::exception& error) { std::cerr << error.what() << '\n'; return 1; }
}
