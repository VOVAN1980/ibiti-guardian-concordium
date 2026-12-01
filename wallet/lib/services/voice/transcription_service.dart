import 'package:flutter/foundation.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';
import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/services/assistant/openai_http.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/assistant/api_key_provider.dart';

/// Thrown when Whisper API returns 429 after all retries.
class SttRateLimitException implements Exception {
  const SttRateLimitException();
  @override
  String toString() => 'Whisper API rate limit (429) after retries';
}

/// Sends recorded audio to OpenAI Whisper (gpt-4o-mini-transcribe)
/// and returns the recognised text.
///
/// Cost: ~$0.003 / minute of audio.
class TranscriptionService {
  TranscriptionService._();
  static final instance = TranscriptionService._();

  static const _log = GuardianLogger('STT');

  static const _endpoint = 'https://api.openai.com/v1/audio/transcriptions';
  static const _model = 'gpt-4o-mini-transcribe';

  /// Transcribe [audioBytes] (m4a/aac format from MicRecorderService).
  /// [languageCode] hint speeds up Whisper (e.g. 'ru', 'en').
  /// When [autoDetectLanguage] is true no language hint is sent, allowing a
  /// user to switch languages without changing the app setting first.
  /// Returns the transcript text, or null on failure.
  Future<String?> transcribe(Uint8List audioBytes,
      {String? languageCode, bool autoDetectLanguage = false}) async {
    final apiKey = await ApiKeyProvider.getOpenAiKey();
    if (apiKey == null) {
      _log.w('No API key available');
      return null;
    }

    // Detect language from settings if not explicitly provided.
    final String? lang = autoDetectLanguage
        ? null
        : languageCode ??
            SettingsService.instance.settings.languageCode
                .trim()
                .toLowerCase()
                .split('_')
                .first;

    _log.d(
      'Uploading ${audioBytes.length}B to Whisper '
      '(lang=${lang ?? 'auto'})',
    );

    try {
      http.MultipartRequest buildRequest() {
        final request = http.MultipartRequest('POST', Uri.parse(_endpoint))
          ..headers['Authorization'] = 'Bearer $apiKey'
          ..fields['model'] = _model
          ..fields['response_format'] = 'text'
          ..files.add(http.MultipartFile.fromBytes(
            'file',
            audioBytes,
            filename: 'audio.m4a',
          ));
        if (lang != null && lang.isNotEmpty) {
          request.fields['language'] = lang;
        }
        return request;
      }

      final sttStarted = DateTime.now();
      final streamed = await OpenAiHttp.send(buildRequest)
          .timeout(const Duration(seconds: 30));
      final body = await streamed.stream.bytesToString();

      if (streamed.statusCode == 200) {
        final transcript = body.trim();
        _log.d('Transcript received');
        _log.i('[AiLatency] stt ms='
            '${DateTime.now().difference(sttStarted).inMilliseconds} '
            'bytes=${audioBytes.length}');
        return transcript.isEmpty ? null : transcript;
      } else if (streamed.statusCode == 429) {
        _log.w('HTTP 429 — rate limited, retrying...');
        // Retry with backoff: 1s, 3s
        for (final delay in const [1, 3]) {
          await Future<void>.delayed(Duration(seconds: delay));
          final retryRes = await OpenAiHttp.send(buildRequest)
              .timeout(const Duration(seconds: 30));
          final retryBody = await retryRes.stream.bytesToString();
          if (retryRes.statusCode == 200) {
            final transcript = retryBody.trim();
            _log.d('Transcript received after retry');
            return transcript.isEmpty ? null : transcript;
          }
          if (retryRes.statusCode != 429) {
            _log.e('HTTP ${retryRes.statusCode} on retry');
            return null;
          }
          _log.w('Still 429, waiting ${delay}s more...');
        }
        // All retries exhausted
        _log.e('429 persists after retries');
        throw const SttRateLimitException();
      } else {
        _log.e('HTTP ${streamed.statusCode}');
        return null;
      }
    } catch (e) {
      if (e is SttRateLimitException) rethrow;
      _log.e('Exception', e);
      return null;
    }
  }
}
