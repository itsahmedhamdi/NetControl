# NetControl

**NetControl** est une application Flutter Web qui regroupe un tableau de bord de supervision locale, une consultation météo avec fonctionnement hors ligne et un outil d’analyse statique ciblée du code Dart.

L’application s’appuie sur un petit backend Python exécuté sur la même machine. Ce backend gère les comptes et l’authentification à deux facteurs, expose les mesures système collectées avec `psutil` et conserve les données d’authentification dans SQLite.

> **Périmètre du projet :** NetControl est un prototype pédagogique destiné à être exécuté localement. Il ne constitue pas une plateforme de supervision ou d’authentification prête pour un déploiement public en production.

---

## Sommaire

- [Fonctionnalités](#fonctionnalités)
- [Architecture](#architecture)
- [Technologies](#technologies)
- [Structure du projet](#structure-du-projet)
- [Prérequis](#prérequis)
- [Installation et lancement](#installation-et-lancement)
- [Première utilisation](#première-utilisation)
- [API locale](#api-locale)
- [Stockage des données](#stockage-des-données)
- [Périmètre de l’analyseur de code](#périmètre-de-lanalyseur-de-code)
- [Limites et sécurité](#limites-et-sécurité)

---

## Fonctionnalités

### 1. Tableau de bord — supervision de la machine

Le tableau de bord affiche les mesures de la machine sur laquelle le backend Python est lancé :

- utilisation du processeur (CPU) ;
- utilisation de la mémoire vive (RAM), en pourcentage et en capacité utilisée/totale ;
- débit réseau entrant et sortant ;
- latence de la requête vers l’API locale ;
- heure de la dernière mesure et graphiques d’évolution CPU/RAM.

Les mesures sont collectées par `psutil` côté Python. Le backend échantillonne les ressources environ toutes les secondes et l’interface Flutter interroge l’API toutes les deux secondes. L’endpoint de mesures nécessite une session authentifiée.

### 2. Comptes et authentification à deux facteurs

NetControl propose un parcours d’inscription et de connexion :

1. création d’un compte avec une adresse e-mail et un mot de passe ;
2. génération d’un secret TOTP propre au compte et affichage d’un QR code ;
3. association avec Google Authenticator ou une application compatible TOTP ;
4. validation d’un code à six chiffres ;
5. lors des connexions suivantes, vérification du mot de passe puis du code TOTP courant ;
6. déconnexion avec révocation de la session côté serveur.

Détails de l’implémentation actuelle :

- mots de passe dérivés avec **PBKDF2-HMAC-SHA256** et un salt aléatoire ;
- codes **TOTP conformes au principe de RFC 6238**, à six chiffres et renouvelés toutes les 30 secondes ;
- vérification côté backend, tolérance limitée au décalage d’horloge et protection contre la réutilisation du même intervalle TOTP ;
- challenges temporaires et sessions à durée limitée stockés côté serveur dans SQLite.

### 3. Météo et consultation hors ligne

La page Météo permet de rechercher une ville et d’afficher :

- température actuelle et température ressentie ;
- description des conditions météorologiques ;
- humidité, vitesse du vent et précipitations ;
- prévisions quotidiennes sur cinq jours, avec températures minimale/maximale et probabilité de précipitations.

Les données sont obtenues depuis les services Open-Meteo :

- [Geocoding API](https://open-meteo.com/en/docs/geocoding-api) pour rechercher une ville et obtenir ses coordonnées ;
- [Forecast API](https://open-meteo.com/en/docs) pour les conditions actuelles et les prévisions.

La page utilise Dio pour les requêtes HTTP et ses interceptors pour journaliser les événements de requête, de réponse et d’erreur. Les résultats météo sont sauvegardés localement avec Hive CE. L’historique conserve jusqu’à 30 consultations. Si l’API ne répond pas, l’application tente d’afficher la dernière donnée enregistrée pour la ville recherchée et indique qu’il s’agit d’une donnée issue du cache.

### 4. Analyse de sécurité du code Dart

La section **Audit sécurité** contient un analyseur local qui accepte un extrait de code Dart collé par l’utilisateur. Il examine trois familles de problèmes :

| Catégorie | Indice recherché | Recommandation associée |
|---|---|---|
| Stockage de secrets | token ou secret enregistré dans un stockage de préférences tel que `SharedPreferences` | utiliser un stockage adapté aux secrets, par exemple `flutter_secure_storage`, selon la plateforme et son modèle de sécurité |
| Informations sensibles dans les logs | mot de passe, token, secret ou en-tête d’autorisation transmis à `print`, `debugPrint` ou à un logger reconnu | supprimer les données sensibles des journaux et ne conserver que des événements non sensibles |
| Expiration JWT / HTTP 401 | réponse 401 sans mécanisme de renouvellement visible, ou renouvellement sans rejeu contrôlé détecté | examiner l’intercepteur Dio, le refresh token, la mise à jour de l’en-tête d’autorisation et le rejeu unique de la requête |

Le rapport présente le statut de chaque contrôle, le numéro de ligne lorsqu’il est disponible, un extrait justificatif, le risque, une recommandation et un niveau de confiance indicatif.

La page propose également trois démonstrations indépendantes :

- écriture, lecture puis suppression d’une **valeur fictive** avec `flutter_secure_storage` ;
- journalisation d’un événement non sensible, sans mot de passe ni token ;
- scénario JWT simulé en mémoire avec Dio : première réponse HTTP 401, renouvellement simulé, puis rejeu de la requête avec réponse HTTP 200.

Ces démonstrations n’altèrent pas le compte réel de l’utilisateur ni sa session NetControl.

---

## Architecture

```text
                         ┌─────────────────────────────┐
                         │       Flutter Web           │
                         │  Dashboard / Login / 2FA     │
                         │  Météo / Analyse de code     │
                         └──────────────┬──────────────┘
                                        │
                ┌───────────────────────┼────────────────────────┐
                │                       │                        │
                ▼                       ▼                        ▼
    ┌────────────────────┐  ┌─────────────────────┐  ┌─────────────────────┐
    │ API Python locale  │  │ Services Open-Meteo │  │ Analyseur Dart      │
    │ 127.0.0.1:8765     │  │ Geocoding + Forecast│  │ local, basé règles  │
    └─────────┬──────────┘  └─────────────────────┘  └─────────────────────┘
              │                       │
       ┌──────┴──────┐                ▼
       ▼             ▼        ┌─────────────────────┐
 ┌──────────┐  ┌──────────┐   │ Cache météo Hive CE │
 │ SQLite   │  │ psutil   │   │ et historique local│
 │ comptes  │  │ CPU/RAM/ │   └─────────────────────┘
 │ sessions │  │ réseau   │
 └──────────┘  └──────────┘
```

- **Flutter** fournit l’interface Web responsive et la navigation.
- **GoRouter** gère les routes et les redirections selon l’état d’authentification.
- **Riverpod** gère l’état de l’authentification et sa propagation dans l’interface.
- **Python** expose l’API locale d’authentification et de mesures système.
- **SQLite** conserve les comptes, challenges et sessions.
- **Hive CE** conserve l’historique météo dans le stockage local du navigateur.
- **Open-Meteo** fournit les données météo via Internet.
- **L’analyseur Dart** examine localement le texte fourni dans l’interface ; le code analysé n’est pas envoyé à un service externe.

---

## Technologies

| Domaine | Technologies |
|---|---|
| Interface | Flutter, Dart, Material 3 |
| Navigation et état | GoRouter, Riverpod |
| Communication HTTP | `http`, Dio |
| Cache local | Hive CE |
| Authentification | Python, PBKDF2-HMAC-SHA256, TOTP, QR code |
| Base de données | SQLite (`sqlite3`, intégré à Python) |
| Mesures système | `psutil` |
| Stockage sécurisé de démonstration | `flutter_secure_storage` |
| API météo | Open-Meteo Geocoding API et Forecast API |

---

## Structure du projet

La structure fonctionnelle principale est organisée comme suit (les dossiers de plateforme Flutter et les fichiers générés ne sont pas tous représentés) :

```text
netcontrol/
├── lib/
│   ├── main.dart
│   ├── weather/
│   │   └── weather_page.dart
│   └── security/
│       ├── atelier4_page.dart
│       └── code_security_analyzer.dart
├── monitor_server.py
├── requirements.txt
├── pubspec.yaml
├── pubspec.lock
├── docs/
└── README.md
```

Le fichier `netcontrol_auth.db` est créé automatiquement à la première exécution du backend. Il s’agit d’un fichier local de données et non d’un fichier source à versionner.

---

## Prérequis

- Flutter SDK avec le support Web activé ;
- Dart, fourni avec Flutter ;
- Google Chrome pour lancer la version Web ;
- Python 3.10 ou une version ultérieure ;
- `pip` pour installer la dépendance Python ;
- une application TOTP sur un téléphone, par exemple Google Authenticator ;
- une connexion Internet pour récupérer les données météo en direct. Le cache permet de consulter les dernières données sauvegardées en cas d’indisponibilité réseau.

Vérifier les outils :

```powershell
flutter doctor
python --version
python -m pip --version
```

---

## Installation et lancement

### 1. Récupérer le dépôt

```powershell
git clone <URL_DU_DEPOT>
cd <NOM_DU_DEPOT>
```

### 2. Installer les dépendances Flutter

```powershell
flutter pub get
```

Les dépendances Dart/Flutter sont déclarées dans `pubspec.yaml` et leurs versions résolues sont consignées dans `pubspec.lock`.

### 3. Installer les dépendances Python

```powershell
python -m pip install -r requirements.txt
```

Le fichier `requirements.txt` contient `psutil` ; SQLite (`sqlite3`) fait partie de la bibliothèque standard de Python.

### 4. Démarrer le backend local

Dans un premier terminal, à la racine du projet :

```powershell
python monitor_server.py
```

Le serveur écoute par défaut sur `http://127.0.0.1:8765`. Laissez ce terminal ouvert pendant l’utilisation de l’application.

Vérifier le démarrage en ouvrant :

```text
http://127.0.0.1:8765/health
```

Une réponse JSON avec le statut `ok` confirme que le backend est accessible.

### 5. Démarrer Flutter Web

Dans un deuxième terminal, toujours à la racine du projet :

```powershell
flutter run -d chrome
```

L’application s’ouvre dans Chrome. Le backend Python et le navigateur doivent être exécutés sur la même machine, car l’adresse API utilisée par le client est `127.0.0.1`.

---

## Première utilisation

1. Depuis l’écran de connexion, choisissez **Créer un nouveau compte**.
2. Saisissez une adresse e-mail valide et un mot de passe d’au moins 10 caractères.
3. Scannez le QR code affiché avec Google Authenticator ou une application TOTP compatible.
4. Saisissez le code à six chiffres affiché par l’application pour activer la 2FA.
5. Lors des connexions suivantes, saisissez l’e-mail, le mot de passe et le code TOTP actuel.
6. Une fois connecté, utilisez les rubriques **Vue générale**, **Météo** et **Audit sécurité**.

Les codes TOTP changent toutes les 30 secondes. Vérifiez que l’heure du téléphone est réglée automatiquement si un code est refusé.

---

## API locale

Le backend expose les routes suivantes :

| Méthode | Endpoint | Description | Authentification |
|---|---|---|---|
| `GET` | `/health` | Vérification de disponibilité du backend | Non |
| `POST` | `/api/auth/register` | Création d’un compte et initialisation de la configuration 2FA | Non |
| `POST` | `/api/auth/login` | Vérification de l’e-mail et du mot de passe ; création d’un challenge | Non |
| `POST` | `/api/auth/2fa/enable` | Activation de la 2FA après validation du premier code TOTP | Challenge de configuration |
| `POST` | `/api/auth/2fa/verify` | Validation du code TOTP lors d’une connexion | Challenge de connexion |
| `POST` | `/api/auth/logout` | Révocation de la session courante | Bearer session token |
| `GET` | `/api/metrics` | Lecture des mesures CPU, RAM et réseau | Bearer session token |

Le backend utilise des jetons de session opaques générés aléatoirement et stocke leur empreinte SHA-256 dans SQLite. **Le flux d’authentification principal de NetControl n’utilise pas JWT.** Le scénario JWT de la section Sécurité est une démonstration isolée avec un adaptateur Dio simulé en mémoire.

---

## Stockage des données

### SQLite — `netcontrol_auth.db`

Le backend crée automatiquement cette base à côté de `monitor_server.py` (sauf si `NETCONTROL_DB_PATH` est défini). Elle contient notamment :

- `users` : adresse e-mail, salt et hash du mot de passe, secret TOTP, état 2FA et compteur anti-rejeu ;
- `challenges` : challenges temporaires d’activation et de connexion ;
- `sessions` : empreintes des jetons de session et dates d’expiration.

### Hive CE — cache météo

Les consultations météo sont conservées localement dans le navigateur. Jusqu’à 30 enregistrements sont gardés pour permettre l’affichage de la dernière donnée connue lorsque l’API météo n’est pas disponible.

> **Important pour GitHub : ne publiez jamais `netcontrol_auth.db`, ni une copie de la base créée pendant vos tests.** Elle contient des données de comptes et des secrets TOTP. Le fichier de base doit rester local ; une nouvelle copie sera créée au lancement du backend sur une autre machine.

---

## Périmètre de l’analyseur de code

L’analyseur est un outil pédagogique **heuristique et basé sur des motifs textuels**. Il examine le code Dart collé dans l’interface et non l’ensemble du dépôt automatiquement.

Il recherche les trois catégories décrites plus haut. Pour améliorer l’analyse JWT, fournissez ensemble l’intercepteur Dio, le code de renouvellement et la logique de rejeu de la requête : un simple extrait contenant `401` peut ne pas suffire à comprendre le flux complet.

Les résultats peuvent comporter des faux positifs ou manquer un problème indirect, réparti sur plusieurs fichiers ou masqué par une abstraction. Un résultat « non observé » ne garantit pas l’absence de vulnérabilité. Les recommandations doivent être vérifiées par un développeur et complétées par des tests.

---

## Limites et sécurité

NetControl est configuré pour une démonstration locale :

- le backend écoute uniquement sur `127.0.0.1` ; il n’est pas exposé aux autres appareils du réseau ;
- la communication avec le backend local utilise HTTP, pas HTTPS ;
- le secret TOTP est actuellement stocké dans SQLite sans chiffrement au repos ; protégez donc le fichier de base ;
- les sessions sont conservées côté serveur pendant une durée limitée et le client conserve le jeton courant en mémoire ;
- la démonstration `flutter_secure_storage` utilise une valeur fictive qu’elle relit puis supprime ; elle ne migre pas le jeton de session réel de l’application ;
- le test JWT utilise un serveur/adaptateur simulé en mémoire et ne représente pas un endpoint JWT déployé ;
- l’analyseur de code n’est pas un moteur SAST complet, un analyseur AST Dart ni un audit exhaustif ;
- les données météo affichées depuis le cache peuvent être anciennes : consultez l’heure de dernière mise à jour et l’indicateur de source.

Pour un déploiement réel, il faudrait notamment ajouter HTTPS, une gestion sécurisée et chiffrée des secrets, des procédures de récupération de compte, une limitation renforcée des tentatives, une configuration stricte des origines et des en-têtes Web, une stratégie de sauvegarde et des tests de sécurité indépendants.

---

## Présentation du projet

NetControl réunit dans une seule application une supervision système locale, une authentification renforcée par 2FA, une consultation météo résiliente et un analyseur de sécurité ciblé pour le code Dart. L’objectif est de proposer une interface cohérente tout en illustrant les échanges entre une application Flutter, une API Python, une base SQLite et des services Web externes.

## Préparation du dépôt GitHub

Avant de publier le dépôt :

1. Vérifiez que `netcontrol_auth.db` et ses fichiers associés ne sont pas suivis par Git.
2. Ne publiez aucune base de données créée pendant les tests : elle contient des données de comptes et des secrets TOTP.
3. Ne publiez pas de mots de passe, codes TOTP, jetons de session ou autres secrets dans les captures d’écran, fichiers de configuration ou journaux.
4. Vérifiez le contenu avec `git status --short` avant le commit.

Un fichier `.gitignore` recommandé est fourni séparément avec ce README. Si le projet possède déjà un `.gitignore`, fusionnez les règles utiles au lieu d’écraser les règles existantes.

## Sources des services externes

- [Open-Meteo — Documentation météo](https://open-meteo.com/en/docs)
- [Open-Meteo — Documentation Geocoding](https://open-meteo.com/en/docs/geocoding-api)
- [RFC 6238 — TOTP: Time-Based One-Time Password Algorithm](https://www.rfc-editor.org/rfc/rfc6238)
