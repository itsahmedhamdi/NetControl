# Périmètre du Code Security Analyzer

L'outil cible strictement les trois traces de l'atelier : stockage de token dans les préférences, secret dans les logs, et traitement d'expiration JWT / 401 / refresh.

Les règles inspectent le texte Dart collé et renvoient un résultat indicatif. Elles ne compilent pas le code et ne parcourent pas le disque du projet.

Pour une analyse complète, fournir ensemble les fichiers qui réalisent l'opération : l'appel de stockage et sa lecture, le logger/interceptor, ainsi que la classe Dio qui gère le refresh.
