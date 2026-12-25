import 'package:bluebubbles/services/transport/messaging_transport.dart';
import 'package:bluebubbles/services/transport/server_transport_support.dart';
import 'package:get/get.dart';
import 'package:get_it/get_it.dart';

/// Active messaging transport engine for the current isolate.
// ignore: non_constant_identifier_names
MessagingTransport get TransportSvc => GetIt.I<MessagingTransport>();

/// Reactive capability flags for the active messaging transport engine.
// ignore: non_constant_identifier_names
Rx<TransportCapabilities> get TransportCaps => TransportSvc.capabilitiesRx;

/// Convenience accessor for BlueBubbles-server-specific APIs (`null` when the
/// active engine is not server-backed).
// ignore: non_constant_identifier_names
ServerTransportSupport? get ServerTransportSvc => TransportSvc.serverSupport;
