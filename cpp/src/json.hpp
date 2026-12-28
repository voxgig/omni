// The omni JSON value model, with a small in-tree parser.
//
// The omni runner must be able to test *any* library, and must add no
// third-party dependencies, so it carries its own JSON support rather than
// borrowing nlohmann/json or the system under test.

#ifndef VOXGIG_OMNI_JSON_HPP
#define VOXGIG_OMNI_JSON_HPP

#include <algorithm>
#include <clocale>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <initializer_list>
#include <sstream>
#include <stdexcept>
#include <string>
#include <utility>
#include <vector>

namespace omni {

// A JSON value. `Absent` is the marker for "no value at all", as distinct
// from `Null`.
class Json {
 public:
  enum class Type { Absent, Null, Bool, Num, Str, List, Map };

  Type type = Type::Absent;
  bool boolval = false;
  double numval = 0.0;
  std::string strval;
  std::vector<Json> listval;
  std::vector<std::pair<std::string, Json>> mapval;

  Json() = default;

  static Json absent() { return Json(); }

  static Json null() {
    Json out;
    out.type = Type::Null;
    return out;
  }

  static Json boolean(bool val) {
    Json out;
    out.type = Type::Bool;
    out.boolval = val;
    return out;
  }

  static Json num(double val) {
    Json out;
    out.type = Type::Num;
    out.numval = val;
    return out;
  }

  static Json str(const std::string& val) {
    Json out;
    out.type = Type::Str;
    out.strval = val;
    return out;
  }

  static Json list(std::initializer_list<Json> entries = {}) {
    Json out;
    out.type = Type::List;
    out.listval.assign(entries.begin(), entries.end());
    return out;
  }

  static Json map(std::initializer_list<std::pair<std::string, Json>> entries = {}) {
    Json out;
    out.type = Type::Map;
    for (const auto& entry : entries) {
      out.set(entry.first, entry.second);
    }
    return out;
  }

  bool ismap() const { return Type::Map == type; }
  bool islist() const { return Type::List == type; }
  bool isnode() const { return ismap() || islist(); }
  bool isabsent() const { return Type::Absent == type; }
  bool isnull() const { return Type::Null == type; }
  bool isnone() const { return isabsent() || isnull(); }
  bool isnum() const { return Type::Num == type; }
  bool isstr() const { return Type::Str == type; }
  bool isbool() const { return Type::Bool == type; }

  // Read a map entry. Returns an absent value when missing.
  Json get(const std::string& key) const {
    if (ismap()) {
      for (const auto& entry : mapval) {
        if (entry.first == key) {
          return entry.second;
        }
      }
    }
    return Json::absent();
  }

  bool has(const std::string& key) const {
    if (!ismap()) {
      return false;
    }
    for (const auto& entry : mapval) {
      if (entry.first == key) {
        return true;
      }
    }
    return false;
  }

  void set(const std::string& key, const Json& val) {
    if (Type::Map != type) {
      type = Type::Map;
    }
    for (auto& entry : mapval) {
      if (entry.first == key) {
        entry.second = val;
        return;
      }
    }
    mapval.emplace_back(key, val);
  }

  void push(const Json& val) {
    if (Type::List != type) {
      type = Type::List;
    }
    listval.push_back(val);
  }

  Json at(size_t index) const {
    if (islist() && index < listval.size()) {
      return listval[index];
    }
    return Json::absent();
  }

  size_t size() const {
    if (islist()) {
      return listval.size();
    }
    if (ismap()) {
      return mapval.size();
    }
    return 0;
  }

  // ---- parsing ----

  static Json parse(const std::string& text) {
    size_t pos = 0;
    skipws(text, pos);
    Json val = parseval(text, pos);
    skipws(text, pos);
    if (pos < text.size()) {
      throw std::runtime_error("omni: trailing JSON content at " + std::to_string(pos));
    }
    return val;
  }

  static Json parsefile(const std::string& path) {
    std::ifstream handle(path);
    if (!handle) {
      throw std::runtime_error("omni: cannot read spec: " + path);
    }
    std::stringstream buffer;
    buffer << handle.rdbuf();
    return parse(buffer.str());
  }

 private:
  static void skipws(const std::string& text, size_t& pos) {
    while (pos < text.size()) {
      char ch = text[pos];
      if (' ' == ch || '\t' == ch || '\n' == ch || '\r' == ch) {
        pos++;
      } else {
        break;
      }
    }
  }

  static Json parseval(const std::string& text, size_t& pos) {
    if (pos >= text.size()) {
      throw std::runtime_error("omni: unexpected end of JSON");
    }

    char ch = text[pos];

    if ('{' == ch) {
      return parsemap(text, pos);
    }
    if ('[' == ch) {
      return parselist(text, pos);
    }
    if ('"' == ch) {
      return Json::str(parsestr(text, pos));
    }
    if ('t' == ch) {
      parseword(text, pos, "true");
      return Json::boolean(true);
    }
    if ('f' == ch) {
      parseword(text, pos, "false");
      return Json::boolean(false);
    }
    if ('n' == ch) {
      parseword(text, pos, "null");
      return Json::null();
    }

    return parsenum(text, pos);
  }

  static void parseword(const std::string& text, size_t& pos, const std::string& word) {
    if (0 != text.compare(pos, word.size(), word)) {
      throw std::runtime_error("omni: bad JSON literal at " + std::to_string(pos));
    }
    pos += word.size();
  }

  static Json parsemap(const std::string& text, size_t& pos) {
    Json out = Json::map();
    pos++;  // {

    skipws(text, pos);
    if (pos < text.size() && '}' == text[pos]) {
      pos++;
      return out;
    }

    for (;;) {
      skipws(text, pos);
      std::string key = parsestr(text, pos);
      skipws(text, pos);

      if (pos >= text.size() || ':' != text[pos]) {
        throw std::runtime_error("omni: expected ':' at " + std::to_string(pos));
      }
      pos++;

      skipws(text, pos);
      out.set(key, parseval(text, pos));
      skipws(text, pos);

      if (pos >= text.size()) {
        throw std::runtime_error("omni: unterminated JSON object");
      }
      if (',' == text[pos]) {
        pos++;
        continue;
      }
      if ('}' == text[pos]) {
        pos++;
        return out;
      }
      throw std::runtime_error("omni: expected ',' or '}' at " + std::to_string(pos));
    }
  }

  static Json parselist(const std::string& text, size_t& pos) {
    Json out = Json::list();
    pos++;  // [

    skipws(text, pos);
    if (pos < text.size() && ']' == text[pos]) {
      pos++;
      return out;
    }

    for (;;) {
      skipws(text, pos);
      out.push(parseval(text, pos));
      skipws(text, pos);

      if (pos >= text.size()) {
        throw std::runtime_error("omni: unterminated JSON array");
      }
      if (',' == text[pos]) {
        pos++;
        continue;
      }
      if (']' == text[pos]) {
        pos++;
        return out;
      }
      throw std::runtime_error("omni: expected ',' or ']' at " + std::to_string(pos));
    }
  }

  static std::string parsestr(const std::string& text, size_t& pos) {
    if (pos >= text.size() || '"' != text[pos]) {
      throw std::runtime_error("omni: expected string at " + std::to_string(pos));
    }
    pos++;

    std::string out;

    while (pos < text.size()) {
      char ch = text[pos++];

      if ('"' == ch) {
        return out;
      }

      if ('\\' != ch) {
        out.push_back(ch);
        continue;
      }

      if (pos >= text.size()) {
        break;
      }

      char escape = text[pos++];
      switch (escape) {
        case '"':
          out.push_back('"');
          break;
        case '\\':
          out.push_back('\\');
          break;
        case '/':
          out.push_back('/');
          break;
        case 'b':
          out.push_back('\b');
          break;
        case 'f':
          out.push_back('\f');
          break;
        case 'n':
          out.push_back('\n');
          break;
        case 'r':
          out.push_back('\r');
          break;
        case 't':
          out.push_back('\t');
          break;
        case 'u': {
          unsigned int code = parsehex4(text, pos);
          if (0xD800 <= code && 0xDBFF >= code) {
            if (pos + 2 > text.size() || '\\' != text[pos] || 'u' != text[pos + 1]) {
              throw std::runtime_error("omni: bad JSON unicode escape (lone surrogate)");
            }
            pos += 2;
            unsigned int low = parsehex4(text, pos);
            if (0xDC00 > low || 0xDFFF < low) {
              throw std::runtime_error("omni: bad JSON unicode escape (lone surrogate)");
            }
            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
          } else if (0xDC00 <= code && 0xDFFF >= code) {
            throw std::runtime_error("omni: bad JSON unicode escape (lone surrogate)");
          }
          addutf8(out, code);
          break;
        }
        default:
          throw std::runtime_error("omni: bad JSON escape at " + std::to_string(pos));
      }
    }

    throw std::runtime_error("omni: unterminated JSON string");
  }

  static unsigned int parsehex4(const std::string& text, size_t& pos) {
    if (pos + 4 > text.size()) {
      throw std::runtime_error("omni: bad JSON unicode escape");
    }
    unsigned int code = 0;
    for (size_t end = pos + 4; pos < end; pos++) {
      char hex = text[pos];
      code *= 16;
      if ('0' <= hex && '9' >= hex) {
        code += static_cast<unsigned int>(hex - '0');
      } else if ('a' <= hex && 'f' >= hex) {
        code += static_cast<unsigned int>(hex - 'a' + 10);
      } else if ('A' <= hex && 'F' >= hex) {
        code += static_cast<unsigned int>(hex - 'A' + 10);
      } else {
        throw std::runtime_error("omni: bad JSON unicode escape");
      }
    }
    return code;
  }

  static void addutf8(std::string& out, unsigned int code) {
    if (0x80 > code) {
      out.push_back(static_cast<char>(code));
    } else if (0x800 > code) {
      out.push_back(static_cast<char>(0xC0 | (code >> 6)));
      out.push_back(static_cast<char>(0x80 | (code & 0x3F)));
    } else if (0x10000 > code) {
      out.push_back(static_cast<char>(0xE0 | (code >> 12)));
      out.push_back(static_cast<char>(0x80 | ((code >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (code & 0x3F)));
    } else {
      out.push_back(static_cast<char>(0xF0 | (code >> 18)));
      out.push_back(static_cast<char>(0x80 | ((code >> 12) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | ((code >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (code & 0x3F)));
    }
  }

  // The index after the digits at span[at].
  static size_t digitsend(const std::string& span, size_t at) {
    while (at < span.size() && '0' <= span[at] && '9' >= span[at]) {
      at++;
    }
    return at;
  }

  // Whether span is a number as JSON spells one: an optional '-', a whole
  // part with no leading zero, an optional fraction, an optional exponent.
  // strtod also reads "+1", "01", "1." and ".5", so it is not asked.
  static bool isjsonnumber(const std::string& span) {
    size_t at = 0;

    if (at < span.size() && '-' == span[at]) {
      at++;
    }

    size_t end = digitsend(span, at);
    if (end == at || ('0' == span[at] && 1 < end - at)) {
      return false;
    }
    at = end;

    if (at < span.size() && '.' == span[at]) {
      end = digitsend(span, at + 1);
      if (end == at + 1) {
        return false;
      }
      at = end;
    }

    if (at < span.size() && ('e' == span[at] || 'E' == span[at])) {
      at++;
      if (at < span.size() && ('-' == span[at] || '+' == span[at])) {
        at++;
      }
      end = digitsend(span, at);
      if (end == at) {
        return false;
      }
      at = end;
    }

    return at == span.size();
  }

  static Json parsenum(const std::string& text, size_t& pos) {
    size_t start = pos;

    while (pos < text.size()) {
      char ch = text[pos];
      if (('0' <= ch && '9' >= ch) || '.' == ch || 'e' == ch || 'E' == ch || '-' == ch ||
          '+' == ch) {
        pos++;
      } else {
        break;
      }
    }

    // The number must be the whole of the scanned run: `1-2` scans as one
    // token, and reading only its head would accept malformed JSON.
    std::string span = text.substr(start, pos - start);
    if (!isjsonnumber(span)) {
      throw std::runtime_error("omni: bad JSON number [" + span + "] at " +
                               std::to_string(start));
    }

    // strtod reads the decimal point of the process's locale, and JSON's is
    // always '.', so strtod is handed the locale's own in its place.
    std::string local = span;
    const char* point = std::localeconv()->decimal_point;
    size_t dot = local.find('.');
    if (std::string::npos != dot && nullptr != point && '\0' != point[0]) {
      local.replace(dot, 1, point);
    }

    char* end = nullptr;
    double val = std::strtod(local.c_str(), &end);
    if (end != local.c_str() + local.size()) {
      throw std::runtime_error("omni: bad JSON number [" + span + "] at " +
                               std::to_string(start));
    }

    return Json::num(val);
  }
};

}  // namespace omni

#endif  // VOXGIG_OMNI_JSON_HPP
