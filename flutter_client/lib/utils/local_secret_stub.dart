class LocalSecret {
  LocalSecret._();

  static const prefix = 'dpapi1:';

  static String wrap(String plain) => plain;

  static String? unwrap(String? stored) => stored;
}
