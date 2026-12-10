# Architecture

Flutter/Dart pour la base commune ; les intégrations natives passent par des plugins (Bonjour/NSD, sélecteur de fichiers, partage Android, glisser-déposer macOS).

```
lib/
  core/                     Dart pur, sans Flutter : testable sur n'importe quelle machine
    identity/               clé Ed25519, certificat TLS auto-signé, document d'identité signé, stockage des clés
    protocol/               modèles d'offre, codes d'erreur, authentification signée des requêtes
    trust/                  appareils approuvés, épinglage de clé (TOFU), révocation
    transfer/               serveur HTTPS (réception), client (envoi), noms de fichiers, SHA-256 en streaming
    discovery/              contrat de découverte, enregistrement TXT, table des appareils avec expiration
    storage/                historique SQLite
  platform/                 adaptateurs plateforme (mDNS via le plugin nsd : Bonjour sur macOS, NsdManager sur Android)
  app/                      contrôleur (assemble les modules), réglages, textes FR, écrans
test/core/                  tests unitaires et de bout en bout (vrai TLS sur la boucle locale)
```

## Cycle réseau

Découvrir (mDNS) → établir TLS (certificat épinglé) → vérifier l'identité signée → présenter l'offre signée → décision (consentement ou appareil approuvé) → jeton → flux binaire par fichier → vérification taille + SHA-256 → renommage atomique → confirmation (`GET /v1/transfers/{id}`).

Voir [PROTOCOL.md](PROTOCOL.md) et [SECURITY.md](SECURITY.md).

## Choix et dépendances (versions verrouillées dans `pubspec.lock`)

| Besoin | Paquet |
|---|---|
| Ed25519 | `cryptography` |
| Certificat X.509 auto-signé | `basic_utils` (pointycastle) |
| SHA-256 en streaming | `crypto` |
| mDNS/DNS-SD | `nsd` (Bonjour macOS, NSD Android) |
| Historique | `sqflite` (`sqflite_common_ffi` en test) |
| Sélecteur de fichiers | `file_picker` |
| Glisser-déposer Finder | `desktop_drop` |
| Partage Android | `receive_sharing_intent` |
| Ouvrir un fichier reçu | `open_filex` |
| Nom système | `device_info_plus` |

Flutter 3.50.2 / Dart 3.14.2. Cible : macOS 13+ (binaire universel Intel + Apple Silicon), Android 10+ (minSdk 29).
