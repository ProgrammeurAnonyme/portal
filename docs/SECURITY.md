# Sécurité

Résumé des mesures du cahier des charges et de leur implémentation.

| Exigence | Implémentation |
|---|---|
| Chiffrement | TLS ≥ 1.2 (`SecurityContext.minimumTlsProtocolVersion`), certificat épinglé par empreinte |
| Authentification par possession de clé | signature Ed25519 de chaque requête, liée au certificat du récepteur (`lib/core/protocol/auth.dart`) |
| Épinglage après approbation, refus si la clé change | `TrustStore` (`lib/core/trust/trust_store.dart`) : `key_changed` côté récepteur et côté émetteur |
| Jetons courts et non réutilisables | 32 octets aléatoires, 10 min glissantes, liés offre + identité, détruits à la fin/annulation |
| Limites de taille et de débit | 64 Go/fichier, 1 Mo de métadonnées, 10 offres/min/adresse, 2 réceptions simultanées |
| Validation stricte | schéma d'offre, `Content-Length` = taille annoncée, octets en trop → 413, SHA-256 final |
| Pas d'exécution automatique | les fichiers sont seulement enregistrés |
| Interfaces locales | connexions non locales refusées ; pas d'UPnP ni de redirection de port |
| Journaux | aucun contenu de fichier, jeton ni clé n'est journalisé |

## Premier contact (TOFU)

Sans vérification indépendante, un attaquant actif présent **lors du tout premier contact** peut se faire passer pour l'autre appareil. Pour s'en prémunir, le dialogue de consentement propose une comparaison facultative d'empreinte (visible aussi dans Réglages > Mon empreinte), sans code à saisir.

## Stockage des clés

* **Android** : fichier `identity.json` dans le stockage privé de l'application (inaccessible aux autres applications sans root). Passage au Android Keystore prévu au Lot 4.
* **macOS** : fichier `identity.json` (permissions 0600) dans `~/Library/Application Support/com.portal.portal/`. Le trousseau macOS avec groupes d'accès exige une équipe Apple Developer, que ce projet n'utilise pas (distribution hors App Store, signature ad hoc).

## App Sandbox macOS

Désactivée : Portal est distribué hors Mac App Store et doit pouvoir écrire dans le dossier de réception choisi par l'utilisateur. Les droits réseau restent déclarés.

## Limites assumées

Réseau public ou hostile = risque accru au premier contact. Le chiffrement ne protège pas contre un fichier malveillant envoyé par un appareil déjà approuvé. Pas d'antivirus intégré.
