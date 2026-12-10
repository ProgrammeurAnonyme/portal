import '../protocol/models.dart';
import '../protocol/auth.dart';

class InboundFile {
  InboundFile(this.index, this.entry);
  final int index;
  final OfferFile entry;
  TransferState state = TransferState.pending;
  int bytesReceived = 0;
  String? savedPath;
  String? error;
}

/// Server-side state of one offer received from a peer.
class InboundSession {
  InboundSession({required this.offer, required this.peer, required this.trusted})
      : files = [for (var i = 0; i < offer.files.length; i++) InboundFile(i, offer.files[i])],
        createdAt = DateTime.now();

  final Offer offer;
  final AuthenticatedPeer peer;

  /// Whether the sender was already approved when the offer arrived.
  final bool trusted;
  final DateTime createdAt;
  final List<InboundFile> files;

  OfferStatus offerStatus = OfferStatus.pending;
  TransferState state = TransferState.pending;
  ConsentDecision? decision;
  bool autoAccepted = false;
  String? token;
  DateTime? tokenExpiresAt;
  String? error;
  DateTime? startedAt;
  DateTime? finishedAt;
  bool cancelRequested = false;

  String get id => offer.id;
  int get totalBytes => offer.totalSize;
  int get bytesReceived => files.fold(0, (a, f) => a + f.bytesReceived);
  bool get isFinal => const {
        TransferState.completed,
        TransferState.refused,
        TransferState.cancelled,
        TransferState.failed,
      }.contains(state);

  Map<String, dynamic> statusJson() => {
        'id': id,
        'state': state.name,
        'bytesReceived': bytesReceived,
        'totalBytes': totalBytes,
        if (error != null) 'error': error,
        'files': [
          for (final f in files)
            {
              'index': f.index,
              'state': f.state.name,
              'bytesReceived': f.bytesReceived,
              'verified': f.state == TransferState.completed,
            }
        ],
      };
}
