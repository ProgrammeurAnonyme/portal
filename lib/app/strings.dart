/// User-facing strings. French by default; the structure is ready for an
/// English table (Lot 3: switch to flutter_localizations + ARB files).
class S {
  static const appName = 'Portal';
  static const home = 'Accueil';
  static const files = 'Fichiers';
  static const history = 'Historique';
  static const settings = 'Réglages';
  static const sendFiles = 'Envoyer des fichiers';
  static const dropHere = 'Déposez des fichiers ici';
  static const orChoose = 'ou cliquez pour choisir';
  static const devices = 'Appareils disponibles';
  static const searching = 'Recherche des appareils Portal sur le réseau local…';
  static const noDevicesHelp =
      "Vérifiez que l'autre appareil a Portal ouvert et qu'il est sur le même Wi-Fi. "
      'Les réseaux invités, certains VPN et pare-feu bloquent la découverte.';
  static const chooseRecipient = 'Choisir le destinataire';
  static const refuse = 'Refuser';
  static const acceptOnce = 'Accepter une fois';
  static const alwaysAllow = 'Toujours autoriser';
  static const cancel = 'Annuler';
  static const transfers = 'Transferts';
  static const trustedDevices = 'Appareils de confiance';
  static const revoke = 'Révoquer';
  static const deviceName = "Nom de l'appareil";
  static const visibility = 'Visible sur le réseau';
  static const autoReceive = 'Réception automatique des appareils approuvés';
  static const notifications = 'Notifications';
  static const receiveFolder = 'Dossier de réception';
  static const version = 'Version';
  static const clearHistory = "Effacer l'historique";
  static const clearHistoryHelp = 'Les fichiers reçus ne sont pas supprimés.';
  static const fingerprint = 'Empreinte';
  static const networkHelp = 'Aide réseau';

  static String incomingTitle(String name) => '$name veut vous envoyer des fichiers';

  static String errorMessage(String? code) => switch (code) {
        'unreachable' => "Appareil indisponible. Vérifiez qu'il est allumé, sur le même Wi-Fi, "
            "et que le réseau n'isole pas les clients.",
        'refused' => 'Le destinataire a refusé.',
        'expired' => "Le destinataire n'a pas répondu à temps.",
        'key_changed' => "L'identité de cet appareil a changé. Par sécurité, le transfert est bloqué. "
            "Révoquez puis approuvez à nouveau l'appareil si c'est normal (réinstallation).",
        'certificate_mismatch' || 'bad_identity_signature' || 'device_mismatch' =>
          "L'identité de l'appareil n'a pas pu être vérifiée.",
        'insufficient_storage' => "Espace insuffisant sur l'appareil destinataire.",
        'too_large' => 'Fichier trop volumineux pour le destinataire.',
        'integrity_failed' => 'Vérification SHA-256 échouée : le fichier reçu a été supprimé.',
        'cancelled' || 'cancelled_by_receiver' || 'cancelled_by_sender' => 'Transfert annulé.',
        'interrupted' => 'Transfert interrompu (connexion perdue).',
        'busy' || 'rate_limited' => 'Le destinataire est occupé. Réessayez dans un instant.',
        'unauthenticated' => "L'autre appareil a refusé l'authentification de cet appareil.",
        'forbidden' || 'identity_unavailable' =>
          "L'autre appareil refuse la connexion (réseau non reconnu comme local).",
        'file_changed' => 'Le fichier a changé pendant l’envoi.',
        _ => 'Le transfert a échoué${code == null ? '' : ' ($code)'}.',
      };
}

String formatBytes(num bytes) {
  const units = ['o', 'Ko', 'Mo', 'Go', 'To'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(i == 0 ? 0 : 1).replaceAll('.', ',')} ${units[i]}';
}
