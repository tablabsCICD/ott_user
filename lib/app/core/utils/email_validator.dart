/// Local part (dots only between characters), then a domain whose labels do
/// not start or end with a hyphen, then a top-level domain of 2+ characters.
final RegExp _emailPattern = RegExp(
  r"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+(\.[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+)*"
  r'@([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+'
  r'[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9]$',
);

/// Whether [value] is a well-formed email address. Leading and trailing
/// whitespace is ignored; callers must also trim before sending it.
bool isValidEmail(String value) => _emailPattern.hasMatch(value.trim());
