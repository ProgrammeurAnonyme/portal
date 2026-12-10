# Portal

Transfert de fichiers local entre macOS et Android, inspiré d'AirDrop, sans cloud, sans compte, sans code à saisir.

* Découverte automatique sur le Wi-Fi (mDNS/DNS-SD : Bonjour sur Mac, NSD sur Android)
* Canal chiffré TLS, identité cryptographique Ed25519 par appareil, consentement à la première réception puis réception automatique des appareils approuvés
* Fichiers de toutes tailles en streaming (testé à 5 Go), vérification SHA-256, aucun écrasement

## État d'avancement (référence : cahier des charges V1.0)

| Lot | Contenu | État |
|---|---|---|
| 1 | Environnement Flutter, architecture, modules, compatibilité | ✅ fait (le prototype 0.1 n'a pas été fourni : base repartie de zéro) |
| 2 | Découverte, protocole sécurisé, identité et consentement, transfert streaming | ✅ fait et testé en automatique ; **à valider sur appareils réels** |
| 3 | Interfaces finales, partage natif, stockage Android accessible, historique, notifications | 🟡 partiel (voir ci-dessous) |
| 4 | Tests réels, optimisation, signature, documentation finale | ⏳ à faire |

### Ce qui est vérifié automatiquement

`flutter test` (20 tests, plus 1 test 5 Go optionnel) : transfert TLS réel sur la boucle locale de plusieurs fichiers (vide, nom Unicode, 8 Mo), SHA-256 identique, doublons sans écrasement, refus, « Toujours autoriser » puis réception automatique, désactivation et révocation, clé d'identité modifiée refusée, certificat inattendu refusé, annulation avec nettoyage, requêtes non signées, rejeu, jeton absent/faux/réutilisé, autre identité, taille incohérente, nom de fichier hostile, empreinte SHA-256 fausse, historique SQLite, découverte (TXT, expiration).

Mesures dans un conteneur Linux (émetteur et récepteur dans le même processus, donc un seul cœur pour chiffrer et déchiffrer) :

* **5 Go** : transfert complet, SHA-256 identique, **+94 Mo** de mémoire au pic (cible < 250 Mo)
* Débit du cœur compilé AOT : **~29 Mo/s** sur 512 Mo (`tool/bench.dart`). Le débit réel dépendra du Wi-Fi : à mesurer sur appareils.

### Ce qui reste à faire ou à valider

* Tests sur Mac Intel/Apple Silicon et Android réels (découverte NSD/Bonjour, permissions, débit Wi-Fi) : **non testé à ce jour**
* Android : export vers Téléchargements (MediaStore), notifications, service de premier plan pour la réception en arrière-plan
* macOS : accès depuis la barre de menus, notifications
* Traduction anglaise (structure prête dans `lib/app/strings.dart`)
* Signature : DMG signé ad hoc, non notarisé (pas de compte Apple Developer, choix assumé) ; APK signé avec une clé de publication dès que les secrets sont configurés

## Documentation

* [Installation et compilation](docs/INSTALL.md) (dont le contournement Gatekeeper)
* [Architecture](docs/ARCHITECTURE.md)
* [Protocole v1](docs/PROTOCOL.md)
* [Sécurité](docs/SECURITY.md)
