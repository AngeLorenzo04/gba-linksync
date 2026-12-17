/// Public Supabase configuration for GBA LinkSync Cloud Sync.
///
/// The publishable key is intentionally client-safe; all user data isolation is
/// enforced server-side in Postgres and Supabase Storage via Row Level Security (RLS).
class SupabaseConfig {
  static const String defaultUrl = 'https://ahznymysioodtzfsffmm.supabase.co';
  static const String publishableKey = 'sb_publishable_Fh0ysIm9FTgM2IkIElU2iQ_Ay4M5u27';

  static String cleanUrl(String url) => url.trim().replaceAll(RegExp(r'/+$'), '');

  /// Returns true when [url] targets a Supabase project rather than a self-hosted Go server.
  static bool isSupabaseUrl(String url) {
    final cleaned = cleanUrl(url).toLowerCase();
    if (cleaned.isEmpty) return false;
    final uri = Uri.tryParse(cleaned);
    if (uri == null || uri.host.isEmpty) return false;
    return uri.host.endsWith('.supabase.co') ||
        uri.host.endsWith('.supabase.in') ||
        cleaned == defaultUrl.toLowerCase();
  }
}
