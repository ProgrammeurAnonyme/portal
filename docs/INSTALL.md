# Installation et compilation

## Récupérer les builds

Chaque push sur `main` (et chaque PR) lance le workflow **build** (GitHub Actions) :
onglet *Actions* du dépôt → dernière exécution → section *Artifacts* :

* `Portal-macos` → `Portal.dmg` (application universelle Intel + Apple Silicon)
* `Portal-android` → `Portal.apk`

Un tag `vX.Y.Z` crée en plus une *Release* GitHub avec les deux fichiers.

## macOS (13 Ventura ou plus récent)

1. Ouvrir `Portal.dmg`, glisser **Portal** dans **Applications**.
2. L'application n'est **pas notarisée** (pas de compte Apple Developer, distribution hors App Store). Au premier lancement, macOS la bloque :
   * **Ventura / Sonoma** : clic droit (ou Ctrl-clic) sur Portal → *Ouvrir* → *Ouvrir*.
   * **Sequoia et plus récent** : lancer Portal une fois, puis *Réglages Système → Confidentialité et sécurité* → en bas, *Ouvrir quand même* pour Portal, confirmer avec le mot de passe.
   * Alternative en Terminal : `xattr -dr com.apple.quarantine /Applications/Portal.app`
3. Accepter la demande d'accès au **réseau local** (indispensable pour la découverte). Si elle a été refusée : *Réglages Système → Confidentialité et sécurité → Réseau local → Portal*.
4. Si le pare-feu macOS est actif, autoriser les connexions entrantes pour Portal.

## Android (10 ou plus récent)

1. Copier `Portal.apk` sur le téléphone ou la tablette et l'ouvrir.
2. Autoriser l'installation depuis cette source si Android le demande.
3. Sans clé de publication configurée (voir ci-dessous), l'APK est signé avec une clé de débogage : il s'installe normalement, mais une future version signée avec la vraie clé devra être installée après désinstallation.

## Compiler soi-même

Prérequis : Flutter 3.50.2 (Dart 3.14.2) ; Xcode récent pour macOS ; Android SDK + JDK 17 pour Android.

```sh
flutter pub get
flutter test                      # tests unitaires et de bout en bout
flutter build macos --release     # build/macos/Build/Products/Release/Portal.app
flutter build apk --release       # build/app/outputs/flutter-apk/app-release.apk
```

Banc d'essai du cœur de transfert (AOT, sans Flutter) :

```sh
dart compile exe tool/bench.dart -o /tmp/portal_bench && /tmp/portal_bench 5120
```

## Clé de publication Android (optionnel)

```sh
keytool -genkey -v -keystore portal-release.jks -keyalg RSA -keysize 4096 -validity 10000 -alias portal
base64 -i portal-release.jks | pbcopy   # macOS
```

Dans GitHub → *Settings → Secrets and variables → Actions*, créer `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. **Sauvegarder le fichier .jks et les mots de passe hors du dépôt** : sans eux, impossible de publier une mise à jour installable par-dessus.
