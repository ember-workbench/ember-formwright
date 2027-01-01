package com.joegaudet.formwright.idempotency;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * A small JSON reader and writer for the problem bodies and the store records, so that the engine
 * has no dependency. It reads each JSON value: an object is a {@link LinkedHashMap}, an array an
 * {@link ArrayList}, a whole number a {@link Long}, another number a {@link Double}, and {@code
 * null} is {@code null}.
 */
public final class Json {

  /** The characters with a short escape. Each has its letter at the same index of the letters. */
  private static final String ESCAPED = "\"\\\b\f\n\r\t";
  private static final String ESCAPE_LETTERS = "\"\\bfnrt";

  private final String text;
  private int position;

  private Json(String text) {
    this.text = text;
  }

  /**
   * Reads a JSON text.
   *
   * @param text the text
   * @return the value
   * @throws IllegalArgumentException for text that is not JSON
   */
  public static Object parse(String text) {
    Json reader = new Json(text);
    reader.skipSpace();
    Object value = reader.value();
    reader.skipSpace();
    if (reader.position != text.length()) {
      throw reader.error("text after the value");
    }
    return value;
  }

  /**
   * Writes a value as JSON: a {@link Map} with string keys, an {@link Iterable}, a {@link
   * CharSequence}, a {@link Number}, a {@link Boolean} or {@code null}.
   *
   * @param value the value
   * @return the JSON text, with no spaces
   */
  public static String write(Object value) {
    StringBuilder out = new StringBuilder();
    write(value, out);
    return out.toString();
  }

  private static void write(Object value, StringBuilder out) {
    switch (value) {
      case null -> out.append("null");
      case CharSequence string -> writeString(string, out);
      case Map<?, ?> map -> writeObject(map, out);
      case Iterable<?> items -> writeArray(items, out);
      default -> writeScalar(value, out);
    }
  }

  private static void writeObject(Map<?, ?> map, StringBuilder out) {
    out.append('{');
    String separator = "";
    for (Map.Entry<?, ?> entry : map.entrySet()) {
      out.append(separator);
      separator = ",";
      writeString((String) entry.getKey(), out);
      out.append(':');
      write(entry.getValue(), out);
    }
    out.append('}');
  }

  private static void writeArray(Iterable<?> items, StringBuilder out) {
    out.append('[');
    String separator = "";
    for (Object item : items) {
      out.append(separator);
      separator = ",";
      write(item, out);
    }
    out.append(']');
  }

  private static void writeScalar(Object value, StringBuilder out) {
    switch (value) {
      case Boolean bool -> out.append(bool);
      case Double number when number.isNaN() || number.isInfinite() ->
          throw new IllegalArgumentException("JSON has no " + number);
      case Number number -> out.append(number);
      default -> throw new IllegalArgumentException("Cannot write " + value.getClass().getName() + " as JSON");
    }
  }

  private static void writeString(CharSequence string, StringBuilder out) {
    out.append('"');
    for (int i = 0; i < string.length(); i++) {
      writeCharacter(string.charAt(i), out);
    }
    out.append('"');
  }

  private static void writeCharacter(char c, StringBuilder out) {
    int escape = ESCAPED.indexOf(c);
    if (escape >= 0) {
      out.append('\\').append(ESCAPE_LETTERS.charAt(escape));
    } else if (c < 0x20) {
      out.append(String.format("\\u%04x", (int) c));
    } else {
      out.append(c);
    }
  }

  private Object value() {
    if (position >= text.length()) {
      throw error("no value");
    }
    char c = text.charAt(position);
    return switch (c) {
      case '{' -> object();
      case '[' -> array();
      case '"' -> string();
      default -> scalar(c);
    };
  }

  private Object scalar(char first) {
    return switch (first) {
      case 't' -> literal("true", Boolean.TRUE);
      case 'f' -> literal("false", Boolean.FALSE);
      case 'n' -> literal("null", null);
      default -> {
        if (first != '-' && !isDigit(first)) {
          throw error("unexpected character");
        }
        yield number();
      }
    };
  }

  private Map<String, Object> object() {
    Map<String, Object> map = new LinkedHashMap<>();
    position++;
    skipSpace();
    if (peek() == '}') {
      position++;
      return map;
    }
    while (true) {
      member(map);
      char c = next();
      if (c == '}') {
        return map;
      }
      if (c != ',') {
        throw error("expected , or }");
      }
    }
  }

  /** Reads one key and its value, with the spaces before and after them. */
  private void member(Map<String, Object> map) {
    skipSpace();
    if (peek() != '"') {
      throw error("a key must be a string");
    }
    String key = string();
    skipSpace();
    expect(':');
    skipSpace();
    map.put(key, value());
    skipSpace();
  }

  private List<Object> array() {
    List<Object> list = new ArrayList<>();
    position++;
    skipSpace();
    if (peek() == ']') {
      position++;
      return list;
    }
    while (true) {
      skipSpace();
      list.add(value());
      skipSpace();
      char c = next();
      if (c == ']') {
        return list;
      }
      if (c != ',') {
        throw error("expected , or ]");
      }
    }
  }

  private String string() {
    expect('"');
    StringBuilder out = new StringBuilder();
    for (char c = next(); c != '"'; c = next()) {
      if (c < 0x20) {
        throw error("a control character in a string");
      }
      out.append(c == '\\' ? escape() : c);
    }
    return out.toString();
  }

  /** The character of an escape, after its backslash. */
  private char escape() {
    char letter = next();
    if (letter == 'u') {
      return unicodeEscape();
    }
    if (letter == '/') {
      return letter;
    }
    int index = ESCAPE_LETTERS.indexOf(letter);
    if (index < 0) {
      throw error("a bad escape");
    }
    return ESCAPED.charAt(index);
  }

  private char unicodeEscape() {
    if (position + 4 > text.length()) {
      throw error("a short \\u escape");
    }
    try {
      char c = (char) Integer.parseInt(text.substring(position, position + 4), 16);
      position += 4;
      return c;
    } catch (NumberFormatException e) {
      throw error("a bad \\u escape");
    }
  }

  private Object number() {
    int start = position;
    skip('-');
    digits();
    boolean fraction = fraction();
    boolean exponent = exponent();
    String number = text.substring(start, position);
    return fraction || exponent ? (Object) Double.parseDouble(number) : wholeNumber(number);
  }

  /** Reads a fraction. Gives {@code false} when the number has none. */
  private boolean fraction() {
    if (!skip('.')) {
      return false;
    }
    digits();
    return true;
  }

  /** Reads an exponent. Gives {@code false} when the number has none. */
  private boolean exponent() {
    if (!skip('e') && !skip('E')) {
      return false;
    }
    if (!skip('+')) {
      skip('-');
    }
    digits();
    return true;
  }

  /** A {@link Long}, or a {@link Double} for a number that is too big for it. */
  private static Object wholeNumber(String number) {
    try {
      return Long.parseLong(number);
    } catch (NumberFormatException e) {
      return Double.parseDouble(number);
    }
  }

  private void digits() {
    int start = position;
    while (position < text.length() && isDigit(text.charAt(position))) {
      position++;
    }
    if (position == start) {
      throw error("expected a digit");
    }
  }

  private static boolean isDigit(char c) {
    return c >= '0' && c <= '9';
  }

  private Object literal(String word, Object value) {
    if (!text.startsWith(word, position)) {
      throw error("expected " + word);
    }
    position += word.length();
    return value;
  }

  private void skipSpace() {
    while (position < text.length()) {
      char c = text.charAt(position);
      if (c != ' ' && c != '\t' && c != '\n' && c != '\r') {
        return;
      }
      position++;
    }
  }

  /** Goes past the next character when it is {@code c}. */
  private boolean skip(char c) {
    if (position >= text.length() || text.charAt(position) != c) {
      return false;
    }
    position++;
    return true;
  }

  private char peek() {
    if (position >= text.length()) {
      throw error("unexpected end");
    }
    return text.charAt(position);
  }

  private char next() {
    char c = peek();
    position++;
    return c;
  }

  private void expect(char c) {
    if (next() != c) {
      throw error("expected " + c);
    }
  }

  private IllegalArgumentException error(String message) {
    return new IllegalArgumentException("Not JSON: " + message + " at " + position);
  }
}
