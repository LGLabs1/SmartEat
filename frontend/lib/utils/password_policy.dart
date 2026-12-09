/// Shared policy for creating or changing passwords.
class PasswordPolicy {
  PasswordPolicy._();

  static const int minLength = 6;
  static const int maxLength = 128;

  static const String helperText =
      'At least $minLength characters, including a letter, number, and special character.';

  static String? validate(
    String? value, {
    String emptyMessage = 'Please enter your password',
  }) {
    final password = value ?? '';
    if (password.isEmpty) return emptyMessage;
    if (password.length < minLength) {
      return 'Password must be at least $minLength characters';
    }
    if (password.length > maxLength) {
      return 'Password must be at most $maxLength characters';
    }
    if (!RegExp(r'[A-Za-z]').hasMatch(password)) {
      return 'Password must include at least one letter';
    }
    if (!RegExp(r'\d').hasMatch(password)) {
      return 'Password must include at least one number';
    }
    if (!RegExp(r'[^A-Za-z0-9]').hasMatch(password)) {
      return 'Password must include at least one special character';
    }
    return null;
  }
}
