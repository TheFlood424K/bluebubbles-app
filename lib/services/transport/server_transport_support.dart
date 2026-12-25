import 'package:bluebubbles/services/network/api/attachment_api.dart';
import 'package:bluebubbles/services/network/api/backup_api.dart';
import 'package:bluebubbles/services/network/api/chat_api.dart';
import 'package:bluebubbles/services/network/api/contact_api.dart';
import 'package:bluebubbles/services/network/api/facetime_api.dart';
import 'package:bluebubbles/services/network/api/fcm_api.dart';
import 'package:bluebubbles/services/network/api/firebase_api.dart';
import 'package:bluebubbles/services/network/api/genmoji_api.dart';
import 'package:bluebubbles/services/network/api/handle_api.dart';
import 'package:bluebubbles/services/network/api/icloud_api.dart';
import 'package:bluebubbles/services/network/api/message_api.dart';
import 'package:bluebubbles/services/network/api/server_api.dart';
import 'package:bluebubbles/services/network/api/sticker_api.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart' hide Response;

/// Server-specific operations available only on server-backed transports such
/// as [BlueBubblesTransport]. Direct engines (rustpush, RCS) return `null` from
/// `MessagingTransport.serverSupport`.
///
/// Keeping these off the core [MessagingTransport] interface avoids forcing
/// direct engines to stub Mac-server admin/Firebase/backup/OAuth APIs while
/// ensuring zero direct `HttpSvc`/`SocketSvc` calls escape the transport layer.
abstract interface class ServerTransportSupport {
  // ── Connection / HTTP client lifecycle ──────────────────────────────────────
  String get origin;
  String? get originOverride;
  set originOverride(String? value);
  Map<String, String> get headers;
  void updateHeaders();
  void resetClient({required Duration connectTimeout, required Duration receiveTimeout, required Duration sendTimeout});
  void initSocket();
  bool get isRawSocketConnected;

  // ── Utility downloads / raw probes ──────────────────────────────────────────
  Future<Response<dynamic>> getUrl(String url, {Options? options, CancelToken? cancelToken});
  Future<Response<dynamic>> downloadFromUrl(
    String url, {
    void Function(int, int)? onReceiveProgress,
    CancelToken? cancelToken,
  });
  Future<void> downloadAppleEmojiFont();
  RxBool get downloadingFont;
  RxnDouble get fontDownloadProgress;
  RxnInt get fontDownloadTotalSize;

  // ── Domain API facades (backed by lib/services/network/api/*) ───────────────
  ServerApi get server;
  FcmApi get fcm;
  FirebaseApi get firebase;
  BackupApi get backup;
  FaceTimeApi get faceTime;
  iCloudApi get icloud;
  ContactApi get contact;
  GenmojiApi get genmoji;
  StickerApi get sticker;
  HandleApi get handle;
  AttachmentApi get attachment;
  ChatApi get chat;
  MessageApi get message;

  /// Parses and emits a raw server/push event map (e.g. from Socket.IO or
  /// Android MethodChannel) onto the owning transport's typed event stream.
  Future<void> ingestRawEvent(
    String event,
    Map<String, dynamic> data, {
    bool isPush = false,
    bool useQueue = true,
  });
}
