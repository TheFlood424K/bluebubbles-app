import 'dart:async';

import 'package:bluebubbles/helpers/ui/facetime_helpers.dart';
import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_it/get_it.dart';

// ignore: non_constant_identifier_names
ActionHandler MessageHandlerSvc =
    Get.isRegistered<ActionHandler>() ? Get.find<ActionHandler>() : Get.put(ActionHandler());

class ActionHandler extends GetxService {
  /// Tracks in-flight real GUIDs (from our own `new-message` events) that
  /// arrived without a `tempGuid`. When a subsequent `updated-message` event
  /// comes in with the same real GUID, it is removed here so the delayed
  /// `new-message` processing is skipped (the updated-message will handle it).
  final List<String> outOfOrderTempGuids = [];

  StreamSubscription<TransportEvent>? _transportSubscription;
  MessagingTransport? _attachedTransport;

  /// Subscribes this handler to typed events from [transport]. Idempotent for
  /// the same transport instance; re-subscribes if the active engine changes.
  void attachToTransport(MessagingTransport transport) {
    if (identical(_attachedTransport, transport) && _transportSubscription != null) return;
    _transportSubscription?.cancel();
    _attachedTransport = transport;
    _transportSubscription = transport.events.listen(
      (event) => unawaited(handleTransportEvent(event)),
      onError: (Object e, StackTrace s) => Logger.error(
        'Error on transport event stream',
        error: e,
        trace: s,
        tag: 'ActionHandler',
      ),
    );
  }

  @override
  void onClose() {
    _transportSubscription?.cancel();
    _transportSubscription = null;
    _attachedTransport = null;
    super.onClose();
  }

  Future<Chat> handleNewOrUpdatedChat(Chat partialData) async {
    final chat = await ChatsSvc.fetchChat(partialData.guid) ?? partialData;

    // Push the updated chat into reactive state so the UI refreshes without
    // requiring an app restart.
    ChatsSvc.updateChat(chat);
    return chat;
  }

  Future<void> handleFaceTimeStatusChange(Map<String, dynamic> data) async {
    if (data["status_id"] == null) return;
    final int statusId = data["status_id"] as int;
    if (statusId == 4) {
      await handleIncomingFaceTimeCall(data);
    } else if (statusId == 6 && data["uuid"] != null) {
      hideFaceTimeOverlay(data["uuid"]!);
    }
  }

  Future<void> handleIncomingFaceTimeCall(Map<String, dynamic> data) async {
    Logger.info("Handling incoming FaceTime call");
    final callUuid = data["uuid"];
    String? address = data["handle"]?["address"];
    String caller = data["address"] ?? "Unknown Number";
    bool isAudio = data["is_audio"];
    Uint8List? chatIcon;

    if (address != null) {
      ContactV2? contact = await ContactsSvcV2.getContact(address);
      if (contact?.avatarPath != null) {
        chatIcon = await ContactsSvcV2.getContactAvatar(contact!.nativeContactId);
      }
      caller = contact?.displayName ?? caller;
    }

    if (!LifecycleSvc.isAlive) {
      if (kIsDesktop) {
        await showFaceTimeOverlay(callUuid, caller, chatIcon, isAudio);
      }
      await NotificationsSvc.createIncomingFaceTimeNotification(callUuid, caller, chatIcon, isAudio);
    } else {
      await showFaceTimeOverlay(callUuid, caller, chatIcon, isAudio);
    }
  }

  Future<void> handleIncomingFaceTimeCallLegacy(Map<String, dynamic> data) async {
    Logger.info("Handling incoming FaceTime call (legacy)");
    String? address = data["caller"];
    String? caller = address;
    Uint8List? chatIcon;

    if (address != null) {
      ContactV2? contact = await ContactsSvcV2.getContact(address);
      if (contact?.avatarPath != null) {
        chatIcon = await ContactsSvcV2.getContactAvatar(contact!.nativeContactId);
      }
      caller = contact?.displayName ?? caller;
      await NotificationsSvc.createIncomingFaceTimeNotification(null, caller!, chatIcon, false);
    }
  }

  static MessageSource _mapSource(TransportEventSource source) => switch (source) {
        TransportEventSource.realtime => MessageSource.socket,
        TransportEventSource.push => MessageSource.methodChannel,
        TransportEventSource.apiResponse => MessageSource.apiResponse,
      };

  /// Handles a typed [TransportEvent] emitted by the active [MessagingTransport].
  Future<void> handleTransportEvent(TransportEvent event) async {
    switch (event) {
      case MessageReceivedEvent():
        final message = event.message;
        if (message.isFromMe == true) {
          if (event.tempGuid == null) {
            // No tempGuid — wait briefly for a paired update carrying tempGuid.
            MessageHandlerSvc.outOfOrderTempGuids.add(message.guid!);
            await Future.delayed(const Duration(milliseconds: 500));
            if (!MessageHandlerSvc.outOfOrderTempGuids.contains(message.guid!)) return;
          } else {
            MessageHandlerSvc.outOfOrderTempGuids.remove(message.guid!);
          }
        }
        await IncomingMsgHandler.handle(
          IncomingPayload(
            type: MessageEventType.newMessage,
            source: _mapSource(event.source),
            chat: event.chat,
            message: message,
            attachments: event.attachments,
            tempGuid: event.tempGuid,
          ),
          front: !event.useQueue,
        );
        return;
      case MessageSendErrorEvent():
        if (!event.message.isSendLater) return;
        await IncomingMsgHandler.handle(
          IncomingPayload(
            type: MessageEventType.updatedMessage,
            source: _mapSource(event.source),
            chat: event.chat,
            message: event.message,
            tempGuid: event.tempGuid,
          ),
          front: !event.useQueue,
        );
        return;
      case MessageUpdatedEvent():
        await IncomingMsgHandler.handle(
          IncomingPayload(
            type: MessageEventType.updatedMessage,
            source: _mapSource(event.source),
            chat: event.chat,
            message: event.message,
            attachments: event.attachments,
            tempGuid: event.tempGuid,
          ),
          front: !event.useQueue,
        );
        return;
      case GroupUpdatedEvent():
        try {
          await MessageHandlerSvc.handleNewOrUpdatedChat(event.chat);
        } catch (e, s) {
          Logger.warn("Failed to handle chat participant change event", error: e, trace: s, tag: 'ActionHandler');
        }
        return;
      case GroupIconChangedEvent():
        final chat = Chat.findOne(guid: event.chatGuid);
        if (chat != null) {
          await Chat.getIcon(chat);
        }
        return;
      case ChatReadStatusChangedEvent():
        final chat = Chat.findOne(guid: event.chatGuid);
        final readBefore = event.lastReadMessageTimestamp;
        if (chat != null && event.isRead && await chat.clearNotificationsForPartialRead(readBefore)) return;
        if (chat != null) {
          await ChatsSvc.setChatHasUnread(
            chat,
            !event.isRead,
            force: event.isRead,
            privateMark: false,
            readBefore: readBefore,
          );
        }
        return;
      case TypingIndicatorEvent():
        final chat = ChatsSvc.findChatByGuid(event.chatGuid);
        if (chat != null) {
          final controller = cvc(chat);
          controller.messageListGate.run(() => controller.showTypingIndicator.value = event.isTyping);
        }
        return;
      case IncomingFaceTimeEvent():
        if (event.legacy) {
          Logger.info("Received legacy incoming FaceTime call");
          await handleIncomingFaceTimeCallLegacy(event.data);
        } else {
          await handleIncomingFaceTimeCall(event.data);
        }
        return;
      case FaceTimeStatusChangedEvent():
        Logger.info("Received FaceTime call status change");
        await handleFaceTimeStatusChange(event.data);
        return;
      case AliasesRemovedEvent():
        Logger.info("Alias(es) removed ${event.aliases}");
        await NotificationsSvc.createAliasesRemovedNotification(event.aliases);
        return;
      case FindMyLocationEvent():
        if (GetIt.I.isRegistered<EventDispatcher>()) {
          EventDispatcherSvc.emit('new-findmy-location', event.data);
        }
        return;
      case ConnectionStateChangedEvent():
        return;
    }
  }
}
