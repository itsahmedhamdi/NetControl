# NetControl

**NetControl** est une application web développée avec **Flutter** et **Python**. Elle réunit un tableau de bord de supervision de la machine locale, un module météo avec consultation hors ligne et un analyseur statique ciblé pour le code Dart.

Le projet illustre l’intégration d’une interface Flutter, d’une API REST locale, d’une base SQLite, de services web externes et d’un mécanisme de cache côté navigateur.

> **Périmètre :** NetControl est un prototype pédagogique destiné à une utilisation locale. Il n’est pas conçu ni audité pour un déploiement public en production.

## Fonctionnalités

### Tableau de bord et supervision locale

Le tableau de bord affiche les informations de la machine sur laquelle le backend Python est exécuté :

- utilisation du processeur (CPU) ;
- utilisation de la mémoire (RAM), en pourcentage et en capacité utilisée/totale ;
- débit réseau entrant et sortant ;
- latence des requêtes vers l’API locale ;
- graphiques d’évolution CPU/RAM et heure de la dernière mesure.

Les mesures système sont collectées par `psutil`. Le backend échantillonne les ressources environ toutes les secondes et Flutter interroge l’API périodiquement. L’endpoint des mesures nécessite une session authentifiée.

### Comptes et authentification à deux facteurs

NetControl propose l’inscription, la connexion et la déconnexion avec validation en deux étapes :

1. création d’un compte à partir d’une adresse e-mail et d’un mot de passe ;
2. génération d’un secret TOTP et affichage d’un QR code ;
3. association du compte avec Google Authenticator ou une application TOTP compatible ;
4. validation d’un code à six chiffres lors de l’activation, puis à chaque connexion.

Le backend utilise PBKDF2-HMAC-SHA256 avec un salt aléatoire pour dériver les mots de passe. Les codes TOTP suivent le principe de la RFC 6238 et changent toutes les 30 secondes. Les challenges et les sessions ont une durée de validité limitée et sont stockés dans SQLite. Le backend empêche également la réutilisation du même intervalle TOTP.

### Météo et consultation hors ligne

Le module météo permet de rechercher une ville et de consulter :

- la température actuelle et la température ressentie ;
- les conditions météorologiques ;
- l’humidité, la vitesse du vent et les précipitations ;
- les prévisions quotidiennes sur cinq jours.

Les données proviennent des services [Open-Meteo Geocoding](https://open-meteo.com/en/docs/geocoding-api) et [Open-Meteo Forecast](https://open-meteo.com/en/docs). Les requêtes HTTP sont réalisées avec Dio. Ses intercepteurs permettent de journaliser les événements réseau. Les résultats sont conservés localement avec Hive CE, dans un historique limité à 30 consultations. Si le service météo est indisponible, l’application tente d’afficher la dernière donnée enregistrée pour la ville recherchée et indique qu’elle provient du cache.

### Analyse de sécurité du code Dart

L’analyseur local accepte un extrait de code Dart collé par l’utilisateur. Il recherche trois catégories de problèmes :

| Catégorie | Indices recherchés | Recommandation |
|---|---|---|
| Stockage de secrets | Token ou secret placé dans un stockage de préférences tel que `SharedPreferences` | Utiliser un stockage adapté aux secrets, par exemple `flutter_secure_storage`, selon la plateforme. |
| Informations sensibles dans les logs | Mot de passe, token, secret ou en-tête d’autorisation transmis à `print`, `debugPrint` ou à un logger reconnu | Retirer les données sensibles des journaux. |
| Expiration JWT / HTTP 401 | Réponse 401 sans renouvellement visible, ou renouvellement sans rejeu contrôlé détecté | Vérifier l’intercepteur Dio, le refresh token, la mise à jour de l’en-tête et le rejeu unique de la requête. |

Le rapport fournit, lorsque cela est possible, le contrôle concerné, le numéro de ligne, un extrait justificatif, le niveau de risque, une recommandation et un niveau de confiance indicatif.

Le module comprend aussi trois démonstrations indépendantes : stockage puis suppression d’une valeur fictive avec `flutter_secure_storage`, journalisation d’un événement non sensible et scénario JWT simulé en mémoire avec Dio (`401`, renouvellement, puis nouvelle réponse `200`). Ces démonstrations ne modifient pas le compte ni la session NetControl.

## Architecture

```mermaid
flowchart TD
    UI[Flutter Web<br/>Dashboard · Login · 2FA · Météo · Analyseur]
    API[API Python locale<br/>127.0.0.1:8765]
    EXT[Services Open-Meteo]
    ANALYZER[Analyseur Dart local]
    DB[(SQLite<br/>Comptes · Challenges · Sessions)]
    SYS[psutil<br/>CPU · RAM · Réseau]
    CACHE[(Hive CE<br/>Cache et historique météo)]

    UI --> API
    UI --> EXT
    UI --> ANALYZER
    API --> DB
    API --> SYS
    EXT --> CACHE
```

- **Flutter** fournit l’interface web et la navigation responsive.
- **GoRouter** gère les routes et les redirections selon l’état d’authentification.
- **Riverpod** gère l’état de l’authentification.
- **Python** expose l’API locale d’authentification et de mesures système.
- **SQLite** conserve les comptes, les challenges et les sessions.
- **Hive CE** conserve les données météo dans le stockage local du navigateur.
- **Open-Meteo** fournit les données météo en ligne.
- **L’analyseur Dart** examine localement le texte collé dans l’interface ; le code analysé n’est pas envoyé à un service externe.

## Technologies

| Domaine | Technologies |
|---|---|
| Interface | Flutter, Dart, Material 3 |
| Navigation et état | GoRouter, Riverpod |
| Communication HTTP | Dio, `http` |
| Cache météo | Hive CE |
| Backend | Python |
| Authentification | PBKDF2-HMAC-SHA256, TOTP, QR code |
| Base de données | SQLite (`sqlite3`) |
| Mesures système | `psutil` |
| Démonstration de stockage sécurisé | `flutter_secure_storage` |
| API météo | Open-Meteo Geocoding et Forecast |

## Prérequis

- Flutter SDK avec le support Web activé ;
- Python 3.10 ou version ultérieure et `pip` ;
- Google Chrome ;
- une application TOTP sur un téléphone, par exemple Google Authenticator ;
- une connexion Internet pour les données météo en direct. Le cache permet de consulter les dernières données enregistrées en cas d’indisponibilité du service.

Vérifiez les installations :

```powershell
flutter doctor
python --version
python -m pip --version
```

## Installation et lancement

### 1. Cloner le dépôt

```powershell
git clone https://github.com/itsahmedhamdi/NetControl.git
cd NetControl
```

### 2. Installer les dépendances Flutter

```powershell
flutter pub get
```

### 3. Installer les dépendances Python

```powershell
python -m pip install -r requirements.txt
```

Le fichier `requirements.txt` contient les dépendances Python nécessaires, notamment `psutil`. `sqlite3` fait partie de la bibliothèque standard de Python.

### 4. Démarrer le backend

Dans un premier terminal, à la racine du projet :

```powershell
python monitor_server.py
```

Le serveur écoute par défaut sur `http://127.0.0.1:8765`. Laissez ce terminal ouvert pendant l’utilisation de l’application. Pour vérifier sa disponibilité, ouvrez `http://127.0.0.1:8765/health` dans le navigateur : une réponse JSON avec le statut `ok` indique que le backend répond.

### 5. Démarrer Flutter Web

Dans un deuxième terminal :

```powershell
flutter run -d chrome
```

Le navigateur et le backend doivent fonctionner sur la même machine, car l’application utilise l’adresse locale `127.0.0.1`.

## Première utilisation

1. Choisissez **Créer un nouveau compte** sur l’écran de connexion.
2. Saisissez une adresse e-mail valide et un mot de passe d’au moins 10 caractères.
3. Scannez le QR code avec Google Authenticator ou une application compatible TOTP.
4. Saisissez le code à six chiffres pour activer la 2FA.
5. Lors des connexions suivantes, utilisez l’e-mail, le mot de passe et le code TOTP courant.
6. Après connexion, accédez aux sections **Vue générale**, **Météo** et **Audit sécurité**.

Les codes TOTP changent toutes les 30 secondes. Si un code est refusé, vérifiez que l’heure du téléphone est réglée automatiquement.

## API locale

| Méthode | Endpoint | Description | Authentification |
|---|---|---|---|
| `GET` | `/health` | Vérification de la disponibilité du backend | Non |
| `POST` | `/api/auth/register` | Création d’un compte et initialisation de la 2FA | Non |
| `POST` | `/api/auth/login` | Vérification de l’e-mail et du mot de passe ; création d’un challenge | Non |
| `POST` | `/api/auth/2fa/enable` | Activation de la 2FA après validation du premier code TOTP | Challenge de configuration |
| `POST` | `/api/auth/2fa/verify` | Validation du code TOTP lors d’une connexion | Challenge de connexion |
| `POST` | `/api/auth/logout` | Révocation de la session courante | Bearer session token |
| `GET` | `/api/metrics` | Lecture des mesures CPU, RAM et réseau | Bearer session token |

Le flux d’authentification principal utilise des jetons de session opaques générés aléatoirement ; leur empreinte SHA-256 est stockée dans SQLite. **L’authentification principale de NetControl n’utilise pas JWT.** Le scénario JWT du module de sécurité est une démonstration isolée avec un adaptateur Dio simulé en mémoire.

## Stockage des données

### SQLite — `netcontrol_auth.db`

Le backend crée automatiquement cette base à côté de `monitor_server.py` (sauf configuration de `NETCONTROL_DB_PATH`). Elle contient notamment :

- `users` : e-mail, salt et hash du mot de passe, secret TOTP, état 2FA et compteur anti-rejeu ;
- `challenges` : demandes temporaires d’activation et de connexion ;
- `sessions` : empreintes des jetons de session et dates d’expiration.

### Hive CE — cache météo

Les consultations météo sont conservées dans le stockage local du navigateur. Jusqu’à 30 enregistrements sont gardés pour permettre l’affichage de la dernière donnée connue lorsque l’API météo est indisponible.

**Ne publiez jamais `netcontrol_auth.db` ni une copie de la base créée pendant les tests.** Elle contient des données de comptes et des secrets TOTP. Le fichier doit rester local et être créé séparément sur chaque machine.

## Portée et limites de l’analyseur

L’analyseur est un outil pédagogique heuristique basé sur des motifs textuels. Il examine le code Dart collé dans l’interface ; il ne scanne pas automatiquement l’ensemble du dépôt et ne constitue pas un moteur SAST complet ni un analyseur AST Dart.

Pour l’analyse JWT, fournissez ensemble l’intercepteur Dio, le code de renouvellement et la logique de rejeu. Un simple extrait contenant `401` ne suffit pas toujours à comprendre le flux complet. Les résultats peuvent inclure des faux positifs ou manquer un problème indirect, réparti sur plusieurs fichiers ou masqué par une abstraction. Un résultat « non observé » ne garantit donc pas l’absence de vulnérabilité. Les recommandations doivent être vérifiées et complétées par des tests.

## Sécurité et limites de déploiement

NetControl est configuré pour une démonstration locale :

- le backend écoute uniquement sur `127.0.0.1` et n’est pas exposé aux autres appareils du réseau ;
- la communication avec le backend local utilise HTTP, et non HTTPS ;
- le secret TOTP est actuellement stocké dans SQLite sans chiffrement au repos ; le fichier de base doit donc être protégé ;
- la démonstration `flutter_secure_storage` utilise une valeur fictive et ne migre pas le jeton de session réel ;
- le scénario JWT utilise un serveur/adaptateur simulé en mémoire et ne représente pas un service JWT déployé ;
- les données météo provenant du cache peuvent être anciennes ; vérifiez l’heure de mise à jour et l’indicateur de source.

Un déploiement réel nécessiterait notamment HTTPS, une gestion chiffrée des secrets, une récupération de compte, une limitation renforcée des tentatives, une configuration stricte des origines et des en-têtes web, des sauvegardes et des tests de sécurité indépendants.

## Références

- [Open-Meteo — Forecast API](https://open-meteo.com/en/docs)
- [Open-Meteo — Geocoding API](https://open-meteo.com/en/docs/geocoding-api)
- [RFC 6238 — TOTP: Time-Based One-Time Password Algorithm](https://www.rfc-editor.org/rfc/rfc6238)
