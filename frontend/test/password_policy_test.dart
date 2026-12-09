import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/utils/password_policy.dart';

void main() {
  test('rejects passwords shorter than six characters', () {
    expect(
      PasswordPolicy.validate('Ab1!'),
      'Password must be at least 6 characters',
    );
  });

  test('requires a letter, a number, and a special character', () {
    expect(
      PasswordPolicy.validate('12345!'),
      'Password must include at least one letter',
    );
    expect(
      PasswordPolicy.validate('abcdef!'),
      'Password must include at least one number',
    );
    expect(
      PasswordPolicy.validate('abc123'),
      'Password must include at least one special character',
    );
  });

  test('accepts alphanumeric passwords with a special character', () {
    expect(PasswordPolicy.validate('abc123!'), isNull);
    expect(PasswordPolicy.validate('MyPass1@'), isNull);
  });

  test('uses the provided empty-field message', () {
    expect(
      PasswordPolicy.validate(
        '',
        emptyMessage: 'Please enter a new password',
      ),
      'Please enter a new password',
    );
  });
}
