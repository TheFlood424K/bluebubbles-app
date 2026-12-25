import 'package:bluebubbles/services/isolates/global_isolate.dart';
import 'package:bluebubbles/services/services.dart';

/// Isolate-dispatchable actions for sending messages through [MessagingTransport].
///
/// Each method accepts `Map<String, dynamic>` (as required by [IsolateAction])
/// and returns the `{'data': ...}` envelope map so the main isolate can hydrate
/// a [Message] via `Message.fromMap(result['data'])`.
class SendMessageActions {
  /// Sends a text message through [TransportSvc].
  static Future<Map<String, dynamic>> sendTextMessage(dynamic data) async {
    final map = data as Map<String, dynamic>;
    final result = await TransportSvc.sendText(
      chatGuid: map['chatGuid'] as String,
      tempGuid: map['tempGuid'] as String,
      text: map['message'] as String,
      method: map['method'] as String?,
      effectId: map['effectId'] as String?,
      subject: map['subject'] as String?,
      replyToGuid: map['selectedMessageGuid'] as String?,
      replyToPartIndex: map['partIndex'] as int?,
      detectLinks: map['ddScan'] as bool? ?? false,
    );
    return result.toEnvelope();
  }

  /// Sends a tapback through [TransportSvc].
  static Future<Map<String, dynamic>> sendTapback(dynamic data) async {
    final map = data as Map<String, dynamic>;
    final result = await TransportSvc.sendReaction(
      chatGuid: map['chatGuid'] as String,
      targetMessageText: map['selectedMessageText'] as String,
      targetMessageGuid: map['selectedMessageGuid'] as String,
      reaction: map['reaction'] as String,
      partIndex: map['partIndex'] as int?,
      emoji: map['emoji'] as String?,
    );
    return result.toEnvelope();
  }

  /// Sends a multipart (mention / mixed-content) message through [TransportSvc].
  static Future<Map<String, dynamic>> sendMultipartMessage(dynamic data) async {
    final map = data as Map<String, dynamic>;
    final rawParts = (map['parts'] as List).cast<Map<String, dynamic>>();
    final parts = rawParts
        .map((p) => MessagePartPayload(
              partIndex: p['partIndex'] as int? ?? 0,
              text: p['text'] as String? ?? '',
              mention: p['mention'] as String?,
              formatting: ((p['textFormatting'] as List?) ?? const []).cast<Map<String, dynamic>>(),
            ))
        .toList();
    final result = await TransportSvc.sendMultipart(
      chatGuid: map['chatGuid'] as String,
      tempGuid: map['tempGuid'] as String,
      parts: parts,
      effectId: map['effectId'] as String?,
      subject: map['subject'] as String?,
      replyToGuid: map['selectedMessageGuid'] as String?,
      replyToPartIndex: map['partIndex'] as int?,
      detectLinks: map['ddScan'] as bool? ?? false,
    );
    return result.toEnvelope();
  }

  /// Sends several attachments as one message through [TransportSvc].
  static Future<Map<String, dynamic>> sendMultiAttachmentMessage(dynamic data) async {
    final map = data as Map<String, dynamic>;
    final chatGuid = map['chatGuid'] as String;
    final tempGuid = map['tempGuid'] as String;
    final files = (map['files'] as List).cast<Map<String, dynamic>>();

    final payloads = files
        .map((file) => OutgoingAttachmentPayload(
              tempGuid: file['guid'] as String,
              filePath: file['path'] as String,
              fileName: file['name'] as String,
              fileSize: 0,
            ))
        .toList();

    final result = await TransportSvc.sendAttachments(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      attachments: payloads,
      effectId: map['effectId'] as String?,
      subject: map['subject'] as String?,
      replyToGuid: map['selectedMessageGuid'] as String?,
      replyToPartIndex: map['partIndex'] as int?,
      onProgress: (attachmentGuid, progress) {
        IsolateEventEmitter.emit(
          IsolateEvent.attachmentUploadProgress,
          {
            'chatGuid': chatGuid,
            'messageGuid': tempGuid,
            'attachmentGuid': attachmentGuid,
            'progress': progress,
          },
        );
      },
    );
    return result.toEnvelope();
  }

  /// Sends an iMessage app balloon through [TransportSvc].
  static Future<Map<String, dynamic>> sendAppMessage(dynamic data) async {
    final map = data as Map<String, dynamic>;
    final result = await TransportSvc.sendAppMessage(
      chatGuid: map['chatGuid'] as String,
      tempGuid: map['tempGuid'] as String,
      payload: AppMessagePayload(
        balloonBundleId: map['balloonBundleId'] as String,
        url: map['url'] as String,
        sessionId: map['sessionId'] as String?,
        appName: map['appName'] as String?,
        appId: map['appId'] as int?,
        summary: map['summary'] as String?,
        caption: map['caption'] as String?,
        imagePath: map['imagePath'] as String?,
        liveLayout: map['liveLayout'] as bool? ?? false,
      ),
    );
    return result.toEnvelope();
  }

  /// Sends an attachment through [TransportSvc].
  static Future<Map<String, dynamic>> sendAttachmentMessage(dynamic data) async {
    final map = data as Map<String, dynamic>;
    final chatGuid = map['chatGuid'] as String;
    final tempGuid = map['tempGuid'] as String;
    final result = await TransportSvc.sendAttachments(
      chatGuid: chatGuid,
      tempGuid: tempGuid,
      attachments: [
        OutgoingAttachmentPayload(
          tempGuid: tempGuid,
          filePath: map['filePath'] as String,
          fileName: map['fileName'] as String,
          fileSize: map['fileSize'] as int,
          isAudioMessage: map['isAudioMessage'] as bool? ?? false,
        ),
      ],
      method: map['method'] as String?,
      effectId: map['effectId'] as String?,
      subject: map['subject'] as String?,
      replyToGuid: map['selectedMessageGuid'] as String?,
      replyToPartIndex: map['partIndex'] as int?,
      chunked: map['chunked'] as bool? ?? false,
      onProgress: (_, progress) {
        IsolateEventEmitter.emit(
          IsolateEvent.attachmentUploadProgress,
          {
            'chatGuid': chatGuid,
            'messageGuid': tempGuid,
            'progress': progress,
          },
        );
      },
    );
    return result.toEnvelope();
  }
}
