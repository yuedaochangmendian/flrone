// Small source scanner shared by the static UI gates (the i18n key gate and
// the icon-button name gate). A regex alone cannot see a call's own arguments:
// a nested tr(...) or a comment inside the parentheses ends a naive match
// early, and a comment between two arguments hides the one that matters.

/// [source] with line and block comments blanked out, so a comment's quotes
/// and parentheses can neither open a string nor unbalance [callBody].
String withoutComments(String source) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final ch = source[i];
    if (ch == "'" || ch == '"') {
      final end = stringEnd(source, i);
      out.write(source.substring(i, end));
      i = end;
      continue;
    }
    if (ch == '/' && i + 1 < source.length && source[i + 1] == '/') {
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (ch == '/' && i + 1 < source.length && source[i + 1] == '*') {
      i += 2;
      while (i + 1 < source.length &&
          !(source[i] == '*' && source[i + 1] == '/')) {
        i++;
      }
      i += 2;
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

/// The index just past the string literal that opens at [start].
int stringEnd(String code, int start) {
  final quote = code[start];
  var i = start + 1;
  while (i < code.length) {
    if (code[i] == '\\') {
      i += 2;
      continue;
    }
    if (code[i] == quote) return i + 1;
    i++;
  }
  return code.length;
}

/// The text between the open parenthesis that ends at [start] - 1 and its
/// matching close parenthesis.
String callBody(String code, int start) {
  var depth = 1;
  var i = start;
  while (i < code.length) {
    final ch = code[i];
    if (ch == "'" || ch == '"') {
      i = stringEnd(code, i);
      continue;
    }
    if (ch == '(') depth++;
    if (ch == ')') {
      depth--;
      if (depth == 0) return code.substring(start, i);
    }
    i++;
  }
  return code.substring(start);
}

/// The 1-based line [index] falls on, for a test failure message.
int lineOf(String source, int index) =>
    source.substring(0, index).split('\n').length;
