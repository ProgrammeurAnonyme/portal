# Protocole Portal v1

Contrat interne entre deux appareils Portal sur le même réseau local. Implémentation : `lib/core/transfer/server.dart` (réception) et `lib/core/transfer/client.dart` (envoi). Tests : `test/core/transfer_e2e_test.dart`.

## 1. Découverte (mDNS / DNS-SD)

Service `_portal._tcp`, nom d'instance `Portal-<12 premiers caractères de l'id>`. Enregistrement TXT (données publiques uniquement) :

| Clé | Contenu |
|-----|---------|
| `id` | identifiant d'installation (32 hex, aléatoire) |
| `n`  | nom affiché (60 caractères max) |
| `p`  | plateforme : `macos`, `android` |
| `v`  | version du protocole (`1`) |
| `fp` | SHA-256 (hex) du certificat TLS de l'appareil |

La découverte ne vaut jamais autorisation. Les appareils non revus depuis 90 s sont retirés de la liste.

## 2. Transport

HTTPS sur TCP, TLS 1.2 minimum (1.3 négocié quand disponible). Certificat auto-signé ECDSA P-256, généré à l'installation. Le client n'accepte **que** le certificat dont l'empreinte a été annoncée dans le TXT, puis le revérifie contre le document d'identité signé (§3). Le serveur refuse toute connexion qui ne vient pas d'une adresse locale (loopback, RFC 1918, lien local, ULA IPv6).

## 3. Identité

* Clé longue durée **Ed25519** générée à l'installation ; la confiance est épinglée sur cette clé, jamais sur le nom ou l'IP.
* `GET /v1/identity` (non authentifié) renvoie `{deviceId, name, platform, publicKey, certificateFingerprint, version, signature}`. La signature Ed25519 couvre tous les champs et **lie l'empreinte du certificat TLS à la clé d'identité**.
* Empreinte affichable : 8 premiers octets de SHA-256(clé publique), ex. `3F2A-91C0-77BE-0D14`, comparable sans saisie de code.

## 4. Authentification des requêtes (preuve de possession de clé)

Toutes les routes sauf `/v1/identity` exigent les en-têtes :

```
X-Portal-Device: <deviceId>
X-Portal-Key: <clé publique Ed25519, base64>
X-Portal-Time: <ms depuis epoch>
X-Portal-Nonce: <16 octets aléatoires, base64url>
X-Portal-Signature: Ed25519( "PORTAL-AUTH-1\n" METHOD "\n" PATH "\n" TIME "\n" NONCE "\n"
                             EMPREINTE_CERT_DU_RECEPTEUR "\n" SHA256(BODY) | "-" "\n" DEVICE_ID )
```

* L'empreinte du certificat du récepteur sert de **liaison de canal** : une signature capturée par un intermédiaire (qui présente forcément un autre certificat) est inutilisable auprès du vrai récepteur.
* Fenêtre d'horloge ±15 min, nonces mémorisés (rejeu → 401).

## 5. Routes

| Méthode | Route | Rôle |
|---|---|---|
| `POST` | `/v1/offers` | Offre : `{id, version, sender:{id,name,platform}, files:[{name,size,sha256}]}`. Réponse `202 {status:"pending"}` ou `200 {status:"accepted", token, expiresAt}` (appareil approuvé avec réception automatique). |
| `GET` | `/v1/offers/{id}?wait=N` | Décision (attente longue jusqu'à 30 s). Si acceptée : `token` à durée limitée, lié à l'offre et à l'identité de l'expéditeur. |
| `PUT` | `/v1/transfers/{id}/{index}` | Flux binaire d'un fichier, `Authorization: Bearer <token>`, `Content-Length` = taille annoncée. Écrit dans `.portal-<id>-<index>.part`, SHA-256 calculé au fil de l'eau, puis renommage atomique. |
| `GET` | `/v1/transfers/{id}` | État, octets reçus, vérification par fichier. |
| `DELETE` | `/v1/transfers/{id}` | Annulation par l'émetteur ; fichiers partiels supprimés, jeton invalidé. |

Seul l'expéditeur authentifié d'une offre peut la consulter (sinon 404, sans fuite d'information).

## 6. États

`discovered → pending → accepted → inProgress → verifying → completed`, ou `refused`, `cancelled`, `failed`.

## 7. Erreurs

Corps JSON `{"error": code, "message"?: ...}`.

| HTTP | code | Cas |
|---|---|---|
| 400 | `invalid_metadata` | offre invalide, index ou `Content-Length` incohérent |
| 400 | `integrity_failed` | SHA-256 ou taille différente → fichier supprimé |
| 401 | `unauthenticated` | signature absente/invalide, rejeu, horloge |
| 403 | `forbidden` | jeton absent, invalide, expiré ou déjà consommé ; pair non local |
| 403 | `key_changed` | appareil connu présentant une autre clé |
| 404 | `not_found` | offre inconnue ou d'un autre expéditeur |
| 409 | `conflict` | offre en double, fichier déjà reçu |
| 410 | `cancelled` | transfert annulé |
| 413 | `too_large` | dépasse les limites (64 Go/fichier par défaut) ou envoie plus que déclaré |
| 429 | `rate_limited` | plus de 10 offres/min depuis une même adresse |
| 503 | `busy` | plus de 2 réceptions simultanées ou 5 offres en attente |
| 507 | `insufficient_storage` | disque plein (ENOSPC) |

## 8. Fichiers

Noms normalisés (dernier composant uniquement, caractères interdits remplacés, pas de fichier caché, 200 caractères max). Aucun écrasement : suffixe ` (1)`, ` (2)`… Les fichiers reçus ne sont jamais exécutés ni ouverts automatiquement.
