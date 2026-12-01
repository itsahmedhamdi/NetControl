# Atelier 04 — Audit de sécurité avant correction

Le support montre un mini-projet volontairement piégé. Les trois traces à rechercher sont :

1. Jeton dans `SharedPreferences` → stockage faible → migration vers `flutter_secure_storage`.
2. Mot de passe dans les logs → secret exposé → suppression des traces sensibles.
3. JWT expiré → requête refusée → renouvellement via Dio Interceptor, puis rejeu contrôlé une seule fois.

## Important : périmètre NetControl actuel

Le flux d'authentification NetControl construit dans les ateliers précédents utilise une session opaque émise par le backend Python. Le client conserve actuellement le token en mémoire (pas dans SharedPreferences), le backend conserve son hash dans SQLite et le code inspecté ne journalise pas les mots de passe. Ce flux n'est pas un JWT et ne possède pas de refresh endpoint JWT.

Par conséquent, la page Atelier 04 est un mini-laboratoire isolé conforme au sujet :
- la valeur du test Secure Storage est fictive et est supprimée après lecture ;
- le test de logs n'enregistre qu'un événement non sensible ;
- le test JWT utilise un transport mock en mémoire pour exécuter le vrai enchaînement Dio : 401 → refresh → retry 200.

Aucun compte réel, mot de passe réel, token de session NetControl ou base SQLite n'est modifié par ces tests.

## Web note

`flutter_secure_storage` sur Web nécessite HTTPS ou `localhost` et utilise une implémentation WebCrypto annoncée comme expérimentale par le package. Pour une production Web, il faut évaluer soigneusement le modèle de menace, configurer les en-têtes de sécurité et ne pas considérer le stockage côté navigateur comme une protection équivalente à un coffre matériel natif.
