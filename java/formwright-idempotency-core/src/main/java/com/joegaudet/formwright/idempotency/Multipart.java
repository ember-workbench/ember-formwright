package com.joegaudet.formwright.idempotency;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Optional;

/** The split of a {@code multipart/form-data} body (FR-3a of the protocol). */
public final class Multipart {

  private static final byte[] CRLF = {'\r', '\n'};
  private static final byte DASH = '-';

  /**
   * The bytes of one part in the body: its headers and its content, with no boundary line.
   *
   * @param start the index of the first byte
   * @param end the index after the last byte
   */
  public record Range(int start, int end) {

    /**
     * The number of bytes.
     *
     * @return {@code end - start}
     */
    public int length() {
      return end - start;
    }
  }

  private Multipart() {}

  /**
   * The boundary of a {@code multipart/form-data} content type. The media type compare and the
   * parameter name compare ignore case. A boundary in quotes loses its quotes.
   *
   * @param contentType the value of the {@code Content-Type} header, or {@code null}
   * @return the boundary, or empty for another media type or no boundary parameter
   */
  public static Optional<String> boundaryOf(String contentType) {
    if (contentType == null || contentType.isEmpty()) {
      return Optional.empty();
    }
    String[] pieces = contentType.split(";", -1);
    if (!isName(pieces[0], "multipart/form-data")) {
      return Optional.empty();
    }
    return Arrays.stream(pieces, 1, pieces.length)
        .filter(Multipart::isBoundary)
        .findFirst()
        .map(parameter -> unquote(parameter.substring(parameter.indexOf('=') + 1).trim()))
        .filter(value -> !value.isEmpty());
  }

  private static boolean isBoundary(String parameter) {
    int equals = parameter.indexOf('=');
    return equals >= 0 && isName(parameter.substring(0, equals), "boundary");
  }

  private static boolean isName(String text, String name) {
    return text.trim().toLowerCase(Locale.ROOT).equals(name);
  }

  private static String unquote(String value) {
    boolean quoted = value.length() >= 2 && value.startsWith("\"") && value.endsWith("\"");
    return quoted ? value.substring(1, value.length() - 1) : value;
  }

  /**
   * Splits a {@code multipart/form-data} body into its parts. A browser makes a new boundary for
   * each send, so the fingerprint uses the parts only.
   *
   * @param body the raw body
   * @param boundary the boundary from {@link #boundaryOf}
   * @return the range of each part (headers and content), or empty when the body has no delimiter
   *     or no closing delimiter
   */
  public static Optional<List<Range>> split(byte[] body, String boundary) {
    byte[] delimiter = ("--" + boundary).getBytes(StandardCharsets.UTF_8);
    byte[] next = new byte[delimiter.length + 2];
    System.arraycopy(CRLF, 0, next, 0, 2);
    System.arraycopy(delimiter, 0, next, 2, delimiter.length);
    int first = firstDelimiter(body, delimiter, next);
    if (first < 0) {
      return Optional.empty();
    }
    int position = first + delimiter.length;
    List<Range> parts = new ArrayList<>();
    while (!isClosing(body, position)) {
      Optional<Range> part = partAfter(body, next, position);
      if (part.isEmpty()) {
        return Optional.empty();
      }
      parts.add(part.get());
      position = part.get().end() + next.length;
    }
    return Optional.of(parts);
  }

  /** The index of the first delimiter: at the start of the body, or after a line end. Else -1. */
  private static int firstDelimiter(byte[] body, byte[] delimiter, byte[] next) {
    if (startsWith(body, delimiter, 0)) {
      return 0;
    }
    int found = indexOf(body, next, 0);
    return found < 0 ? -1 : found + CRLF.length;
  }

  /** Whether the delimiter that ends at {@code position} is the closing one: two dashes follow it. */
  private static boolean isClosing(byte[] body, int position) {
    return position + 1 < body.length && body[position] == DASH && body[position + 1] == DASH;
  }

  /** The part after the delimiter that ends at {@code position}. Empty when the part has no end. */
  private static Optional<Range> partAfter(byte[] body, byte[] next, int position) {
    int lineEnd = indexOf(body, CRLF, position);
    if (lineEnd < 0) {
      return Optional.empty();
    }
    int start = lineEnd + CRLF.length;
    int end = indexOf(body, next, start);
    return end < 0 ? Optional.empty() : Optional.of(new Range(start, end));
  }

  private static boolean startsWith(byte[] haystack, byte[] needle, int from) {
    if (from + needle.length > haystack.length) {
      return false;
    }
    for (int i = 0; i < needle.length; i++) {
      if (haystack[from + i] != needle[i]) {
        return false;
      }
    }
    return true;
  }

  /**
   * The first index of a byte sequence.
   *
   * @param haystack the bytes to search
   * @param needle the bytes to find
   * @param from the first index to try
   * @return the index, or -1
   */
  public static int indexOf(byte[] haystack, byte[] needle, int from) {
    byte first = needle[0];
    int last = haystack.length - needle.length;
    for (int i = Math.max(from, 0); i <= last; i++) {
      if (haystack[i] == first && startsWith(haystack, needle, i)) {
        return i;
      }
    }
    return -1;
  }
}
