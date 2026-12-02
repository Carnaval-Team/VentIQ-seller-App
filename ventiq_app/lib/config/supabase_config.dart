import 'package:flutter/foundation.dart';

class SupabaseConfig {
  // Rama de debug (newa) -> se usa con `flutter run` / `flutter build apk --debug`
  static const String _debugUrl = 'https://qhprswhhfasrikhawjoz.supabase.co';
  static const String _debugAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InFocHJzd2hoZmFzcmlraGF3am96Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTAzNTg0NjksImV4cCI6MjEwNTkzNDQ2OX0.2CsGM_HCmBXNmPs7I8qTmQ9_-ouNsJquamKA593R82s';

  // Rama principal (main) -> se usa con `flutter run --release` / `flutter build apk --release`
  // Tiene que ser la clave anon. La de service_role hace que, al perderse la
  // sesión, PostgREST entre sin usuario y `check_user_has_access_to_tienda`
  // responda que no hay permiso en la tienda.
  static const String _releaseUrl = 'https://vsieeihstajlrdvpuooh.supabase.co';
  static const String _releaseAnonKey =
      'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZzaWVlaWhzdGFqbHJkdnB1b29oIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTQ1MzIyMDYsImV4cCI6MjA3MDEwODIwNn0.ZQmME9zoNTd77WwblxosRv5nnyMTWN8pKkDA6UMKcO4';

  static const String supabaseUrl = kReleaseMode ? _releaseUrl : _debugUrl;
  static const String supabaseAnonKey =
      kReleaseMode ? _releaseAnonKey : _debugAnonKey;
}
